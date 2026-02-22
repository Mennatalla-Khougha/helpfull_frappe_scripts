#!/bin/bash
set -e

#############################################################
# Fast Migration Script
# Temporarily boosts MariaDB settings for faster bench migrate
#############################################################

SITE="vue.localhost"
BENCH_DIR="/home/frappe/frappe-bench"
CONFIG_FILE="/etc/mysql/mariadb.conf.d/99-fast-migrate.cnf"

echo "============================================"
echo "  FAST MIGRATION"
echo "============================================"
echo "Site:     $SITE"
echo ""

# ========================================================
# STEP 1: Boost MariaDB
# ========================================================
echo "[1/3] Boosting MariaDB server settings ..."

# Same boosted settings as restore
sudo tee "$CONFIG_FILE" > /dev/null <<'CNFEOF'
[mysqld]
innodb_buffer_pool_size = 4G
innodb_log_file_size    = 1G
innodb_log_buffer_size  = 256M
innodb_flush_log_at_trx_commit = 0
innodb_doublewrite      = 0
innodb_io_capacity      = 2000
innodb_io_capacity_max  = 4000
max_allowed_packet      = 512M
innodb_flush_method     = O_DIRECT
innodb_change_buffering = none
key_buffer_size         = 256M
CNFEOF

echo "  Restarting MariaDB ..."
sudo systemctl restart mariadb
sleep 2

# Verify settings
bench --site "$SITE" mariadb --execute "SELECT @@innodb_buffer_pool_size/1024/1024/1024 AS buffer_pool_gb, @@innodb_flush_log_at_trx_commit AS flush_log" 2>/dev/null

echo "  ✓ Settings boosted"

# ========================================================
# STEP 2: Run Migration
# ========================================================
echo ""
echo "[2/3] Running bench migrate ..."
echo "  Started at: $(date '+%Y-%m-%d %H:%M:%S')"
START_TIME=$(date +%s)

cd "$BENCH_DIR"
bench --site "$SITE" migrate

END_TIME=$(date +%s)
ELAPSED=$((END_TIME - START_TIME))
MINUTES=$((ELAPSED / 60))
SECS=$((ELAPSED % 60))

echo "  Finished at: $(date '+%Y-%m-%d %H:%M:%S')"
echo "  Duration: ${MINUTES}m ${SECS}s"

# ========================================================
# STEP 3: Cleanup
# ========================================================
echo ""
echo "[3/3] Restoring safe MariaDB settings ..."
sudo rm -f "$CONFIG_FILE"
sudo systemctl restart mariadb
sleep 2

echo "  Done."
echo ""
echo "============================================"
echo "  ✔ MIGRATION COMPLETE in ${MINUTES}m ${SECS}s"
echo "============================================"
