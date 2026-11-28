#!/bin/bash

# Script for updating IP addresses in BigBlueButton configuration files

# Variables
old_ip="XXX.XXX.XXX.XXX"
new_ip="XXX.XXX.XXX.XXX"
fqdn="bbbX.example.com"
dry_run=false

# Let's Encrypt / certbot settings
get_cert=true
email="you@example.com"
webroot="/var/www/bigbluebutton-default/assets/"

# nginx site config that holds the server_name directive
nginx_site="/etc/nginx/sites-available/bigbluebutton"

# haproxy terminates TLS on :443 and proxies to nginx; its config and
# certificate bundle must follow the new IP and fqdn too
haproxy_config="/etc/haproxy/haproxy.cfg"
haproxy_certbundle="/etc/haproxy/certbundle.pem"
certbot_cert_dir="/etc/letsencrypt/live/$fqdn"
haproxy_deploy_hook="/etc/letsencrypt/renewal-hooks/deploy/haproxy"

# Array of configuration files
config_files=(/etc/turnserver.conf /usr/share/bigbluebutton/nginx/sip.nginx /etc/bigbluebutton/bbb-web.properties /usr/share/bbb-web/WEB-INF/classes/bigbluebutton.properties /etc/nginx/sites-available/bigbluebutton /opt/freeswitch/etc/freeswitch/vars.xml /opt/freeswitch/etc/freeswitch/sip_profiles/external.xml /usr/local/bigbluebutton/core/scripts/bigbluebutton.yml /etc/bigbluebutton/nginx/sip.nginx /usr/local/bigbluebutton/bbb-webrtc-sfu/config/default.yml /etc/bigbluebutton/bbb-webrtc-sfu/production.yml /usr/share/meteor/bundle/programs/server/assets/app/config/settings.yml /etc/bigbluebutton/bbb-html5.yml /usr/share/bbb-web/WEB-INF/classes/spring/turn-stun-servers.xml)

# Loop through the config files and update IP addresses
for file in "${config_files[@]}"; do
    if [ -f "$file" ]; then
        # Check if the file exists
        if $dry_run ; then
            echo "Updating IP address in $file"
        else
            echo "Updating IP address in $file"
            sed -i "s/$old_ip/$new_ip/g" "$file"
        fi
    else
        echo "$file not found"
    fi
done

# Point nginx's server_name at the new fqdn
if [ -f "$nginx_site" ]; then
    if $dry_run ; then
        echo "Dry run: server_name in $nginx_site would be set to $fqdn"
    else
        echo "Setting server_name in $nginx_site to $fqdn"
        sed -i -E "s|^([[:space:]]*)server_name[[:space:]]+[^;]+;|\1server_name $fqdn;|" "$nginx_site"
        nginx -t && systemctl reload nginx
    fi
else
    echo "$nginx_site not found"
fi

# Obtain a Let's Encrypt certificate for the fqdn
if $get_cert ; then
    if ! command -v certbot >/dev/null 2>&1; then
        echo "certbot not found; skipping certificate request for $fqdn"
    elif $dry_run ; then
        echo "Dry run: a certificate for $fqdn would be requested with certbot (email: $email)"
    else
        certbot --email "$email" --agree-tos --rsa-key-size 4096 \
            -w "$webroot" -d "$fqdn" \
            --deploy-hook 'systemctl reload nginx' --webroot --non-interactive certonly
    fi
else
    echo "get_cert is false; skipping certificate request for $fqdn"
fi

# Set IP address
if $dry_run ; then
    echo "Dry run: IP address would be set to $fqdn"
else
    bbb-conf --setip "$fqdn"
fi

# Update haproxy: the TURN backend still uses the old IP, and haproxy serves
# its own certificate bundle on :443 rather than the one nginx uses.
# Without this, TURN stays bound to an unreachable address and :443 keeps
# presenting the old certificate.
if [ -f "$haproxy_config" ]; then
    if $dry_run ; then
        echo "Dry run: old IP in $haproxy_config would be replaced with $new_ip"
        echo "Dry run: $haproxy_certbundle would be rebuilt from $certbot_cert_dir"
    else
        echo "Updating old IP in $haproxy_config"
        sed -i "s/$old_ip/$new_ip/g" "$haproxy_config"
        if haproxy -c -f "$haproxy_config" >/dev/null 2>&1; then
            if [ -f "$certbot_cert_dir/fullchain.pem" ] && [ -f "$certbot_cert_dir/privkey.pem" ]; then
                echo "Rebuilding $haproxy_certbundle from $certbot_cert_dir"
                cat "$certbot_cert_dir/fullchain.pem" > "$haproxy_certbundle.new"
                echo >> "$haproxy_certbundle.new"
                cat "$certbot_cert_dir/privkey.pem" >> "$haproxy_certbundle.new"
                chmod 0640 "$haproxy_certbundle.new"
                chown root:haproxy "$haproxy_certbundle.new" 2>/dev/null
                mv "$haproxy_certbundle.new" "$haproxy_certbundle"
            else
                echo "No certificate for $fqdn in $certbot_cert_dir; leaving $haproxy_certbundle unchanged"
            fi
            if [ -w "$haproxy_deploy_hook" ]; then
                echo "Pointing $haproxy_deploy_hook at $fqdn"
                sed -i -E "s|/etc/letsencrypt/live/[^/]+/|/etc/letsencrypt/live/$fqdn/|g" "$haproxy_deploy_hook"
            fi
            systemctl reload haproxy
        else
            echo "haproxy config test failed; not reloading haproxy"
        fi
    fi
else
    echo "$haproxy_config not found"
fi

# coturn keeps its listening/relay sockets bound at start-up, and
# bbb-conf --restart does not restart it, so the edited turnserver.conf
# would never take effect without this
if systemctl list-unit-files 2>/dev/null | grep -q '^coturn\.service'; then
    if $dry_run ; then
        echo "Dry run: coturn would be restarted"
    else
        echo "Restarting coturn"
        systemctl restart coturn
    fi
else
    echo "coturn service not found"
fi

# Update IP addresses in bbb-monitoring
if [ -d "/root/bbb-monitoring" ]; then
    cd /root/bbb-monitoring
    if [ -f "docker-compose.yaml" ]; then
        if ! $dry_run ; then
            sed -i "s/$old_ip/$new_ip/g" docker-compose.yaml
            docker-compose up -d --force-recreate
        else
            echo "Dry run: IP address in /root/bbb-monitoring/docker-compose.yaml would be updated"
        fi
    else
        echo "File docker-compose.yaml does not exist in /root/bbb-monitoring"
    fi
else
    echo "Directory /root/bbb-monitoring does not exist"
fi

# Restart BigBlueButton
if ! $dry_run ; then
    bbb-conf --restart
else
    echo "Dry run: BigBlueButton would be restarted"
fi

# print bigbluebutton's secret
bbb-conf --secret
