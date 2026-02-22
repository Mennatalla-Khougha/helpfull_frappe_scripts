#!/bin/bash

#############################################################
# Fast Database Restore Script
#############################################################

BACKUP_FILE="/home/frappe/frappe-bench/20260122_163909-s-dev_localhost-database.sql.gz"
SITE="s16.localhost"
BENCH_DIR="/home/frappe/frappe-bench"
CONFIG_FILE="/etc/mysql/mariadb.conf.d/99-fast-import.cnf"

# --- Get DB credentials ---
DB_NAME=$(python3 -c "import json; d=json.load(open('$BENCH_DIR/sites/$SITE/site_config.json')); print(d.get('db_name',''))")
DB_PASS=$(python3 -c "import json; d=json.load(open('$BENCH_DIR/sites/$SITE/site_config.json')); print(d.get('db_password',''))")
DB_USER="${DB_NAME}"

# Auth file (avoids password-on-command-line warning)
MYCNF=$(mktemp)
cat > "$MYCNF" <<EOF
[client]
user=${DB_USER}
password=${DB_PASS}
EOF
trap "rm -f $MYCNF" EXIT

echo "============================================"
echo "  FAST DATABASE RESTORE"
echo "============================================"
echo "Backup:   $BACKUP_FILE ($(du -h "$BACKUP_FILE" | cut -f1))"
echo "Site:     $SITE"
echo "Database: $DB_NAME"
echo ""

# --- Tables to skip (data only, structure is kept) ---
# The awk filter skips the entire LOCK/INSERT/UNLOCK block for these tables
SKIP_TABLES=(
    "tabAccess Log"
    "tabActivity Log"
    "tabScheduled Job Log"
    "tabError Log"
    "tabRoute History"
    "tabView Log"
    "tabVersion"
    "tabWeb Page View"
)

echo "Skipping INSERT data for:"
for tbl in "${SKIP_TABLES[@]}"; do
    echo "  ✗ $tbl"
done
echo ""

# Build awk skip pattern (pipe-delimited for matching)
SKIP_PATTERN=""
for tbl in "${SKIP_TABLES[@]}"; do
    if [ -z "$SKIP_PATTERN" ]; then
        SKIP_PATTERN="$tbl"
    else
        SKIP_PATTERN="${SKIP_PATTERN}|${tbl}"
    fi
done

# Create awk filter script that skips entire LOCK..UNLOCK blocks for listed tables
AWK_FILTER=$(cat <<'AWKEOF'
BEGIN { skip = 0 }
/^LOCK TABLES `/ {
    tbl = $0
    sub(/^LOCK TABLES `/, "", tbl)
    sub(/`.*/, "", tbl)
    if (tbl ~ SKIP_PATTERN) {
        skip = 1
        next
    }
}
/^UNLOCK TABLES/ {
    if (skip) {
        skip = 0
        next
    }
}
{ if (!skip) print }
AWKEOF
)

# ========================================================
# STEP 1: Boost MariaDB
# ========================================================
echo "[1/4] Boosting MariaDB server settings ..."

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

sudo systemctl restart mariadb
sleep 2
echo "  ✓ buffer_pool=4GB, log_file=1GB, flush_log=0, doublewrite=OFF"

# ========================================================
# STEP 2: Drop existing tables
# ========================================================
echo ""
echo "[2/4] Clearing existing tables ..."

TABLES=$(mysql --defaults-extra-file="$MYCNF" "$DB_NAME" -N -e "SHOW FULL TABLES WHERE Table_type = 'BASE TABLE'" 2>/dev/null | awk '{print $1}')
SEQUENCES=$(mysql --defaults-extra-file="$MYCNF" "$DB_NAME" -N -e "SHOW FULL TABLES WHERE Table_type = 'SEQUENCE'" 2>/dev/null | awk '{print $1}')

if [ -n "$TABLES" ] || [ -n "$SEQUENCES" ]; then
    (
        echo "SET FOREIGN_KEY_CHECKS = 0;"
        for t in $TABLES; do
            echo "DROP TABLE IF EXISTS \`$t\`;"
        done
        for s in $SEQUENCES; do
            echo "DROP SEQUENCE IF EXISTS \`$s\`;"
        done
        echo "SET FOREIGN_KEY_CHECKS = 1;"
    ) | mysql --defaults-extra-file="$MYCNF" "$DB_NAME" 2>/dev/null
    echo "  ✓ Cleared"
else
    echo "  ✓ Already empty"
fi

# ========================================================
# STEP 3: Restore
# ========================================================
echo ""
echo "[3/4] ===== RESTORING DATABASE ====="
echo "  Started at: $(date '+%Y-%m-%d %H:%M:%S')"
START_TIME=$(date +%s)

PREAMBLE="SET SESSION foreign_key_checks = 0;
SET SESSION unique_checks = 0;
SET SESSION autocommit = 0;
SET SESSION sql_mode = 'NO_AUTO_VALUE_ON_ZERO';"

POSTAMBLE="
COMMIT;
SET SESSION foreign_key_checks = 1;
SET SESSION unique_checks = 1;
SET SESSION autocommit = 1;"

# Decompress
DECOMPRESS="gzip -dc"
command -v pigz &>/dev/null && DECOMPRESS="pigz -dc" && echo "  Using pigz"

# Run restore with awk filter for table skipping
ERRLOG=$(mktemp)
(
    echo "$PREAMBLE"
    $DECOMPRESS "$BACKUP_FILE" | awk -v SKIP_PATTERN="$SKIP_PATTERN" "$AWK_FILTER"
    echo "$POSTAMBLE"
) | mysql --defaults-extra-file="$MYCNF" "$DB_NAME" 2>"$ERRLOG"

RET=$?
END_TIME=$(date +%s)
ELAPSED=$((END_TIME - START_TIME))
MINUTES=$((ELAPSED / 60))
SECS=$((ELAPSED % 60))

echo "  Finished at: $(date '+%Y-%m-%d %H:%M:%S')"
echo "  Duration: ${MINUTES}m ${SECS}s"

if [ $RET -ne 0 ]; then
    echo "  ⚠ mysql exited with code $RET"
    echo "  Error details:"
    tail -20 "$ERRLOG"
fi
rm -f "$ERRLOG"

# ========================================================
# STEP 4: Cleanup
# ========================================================
echo ""
echo "[4/4] Restoring safe MariaDB settings ..."
sudo rm -f "$CONFIG_FILE"
sudo systemctl restart mariadb
sleep 2

cd "$BENCH_DIR"
bench --site "$SITE" clear-cache 2>/dev/null || true

echo ""
echo "============================================"
echo "  ✔ RESTORE COMPLETE in ${MINUTES}m ${SECS}s"
echo "============================================"
echo ""
echo "Next steps:"
echo "  bench --site $SITE migrate"
echo "  bench --site $SITE clear-cache"
echo ""
