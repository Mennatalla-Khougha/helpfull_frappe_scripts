#!/bin/bash

# Configuration
TARGET_IP="192.168.56.102"
BENCH_DIR="/home/frappe/frappe-bench"
NGINX_CONF="$BENCH_DIR/config/nginx.conf"

# Ensure we are in the bench directory
cd "$BENCH_DIR" || exit 1

echo "Fetching available sites..."
# Get sites list, excluding common non-site files/dirs
sites=($(ls -F sites/ | grep "/" | grep -v "assets/" | sed 's/\///g'))

if [ ${#sites[@]} -eq 0 ]; then
    echo "No sites found in sites/ directory."
    exit 1
fi

echo "Select the site to serve on $TARGET_IP:"
PS3="Enter number: "
select site in "${sites[@]}"; do
    if [ -n "$site" ]; then
        echo "You selected: $site"
        SELECTED_SITE="$site"
        break
    else
        echo "Invalid selection. Try again."
    fi
done

echo "--------------------------------------------------"
echo "Switching $TARGET_IP to $SELECTED_SITE..."
echo "--------------------------------------------------"

# Remove domain from all other sites
for s in "${sites[@]}"; do
    if [ "$s" != "$SELECTED_SITE" ]; then
        echo "Removing $TARGET_IP from $s..."
        # We suppress output but check for success implicitly by proceeding
        bench setup remove-domain --site "$s" "$TARGET_IP" > /dev/null 2>&1
    fi
done

# Add domain to selected site
echo "Adding $TARGET_IP to $SELECTED_SITE..."
bench setup add-domain --site "$SELECTED_SITE" "$TARGET_IP"

echo "Regenerating Nginx configuration..."
bench setup nginx --yes

echo "Patching Nginx configuration (fixing log format)..."
# Remove ' main' from access_log directive if present
if grep -q "access_log .* main;" "$NGINX_CONF"; then
    sed -i 's/access_log \(.*\) main;/access_log \1;/g' "$NGINX_CONF"
    echo "Patched $NGINX_CONF"
else
    echo "Patch not needed or pattern not found."
fi

echo "Reloading Nginx..."
sudo service nginx reload

echo "--------------------------------------------------"
echo "Success! $SELECTED_SITE is now serving on http://$TARGET_IP"
echo "--------------------------------------------------"
