# OrderRestro Desktop Backup & Restore Guide

OrderRestro stores all mutable data **outside** the application bundle so app updates never overwrite your restaurant's data.

---

## 1. Where Your Data Lives

| Platform | Data Directory | Contents |
| --- | --- | --- |
| **macOS** | `~/Library/Application Support/OrderRestro/` | `config.json`, `server/pgdata/`, `server/uploads/`, `server/backend.env`, `server/logs/`, `backups/` |
| **Windows** | `%LOCALAPPDATA%\OrderRestro\` | `config.json`, `server\pgdata\`, `server\uploads\`, `server\backend.env`, `server\logs\` |

Never delete `pgdata`, `uploads`, or `backend.env` during normal upgrades.

---

## 2. Backup & Restore on macOS (In-App)

1. Open **OrderRestro → Server & Network Status…** (`⌘,`).
2. Under **Data Safety & Diagnostics**:
   - Click **Backup Database & Uploads…** to save a `.tar.gz` archive containing `database.dump` (`pg_dump -Fc`) and your `uploads/` folder.
   - Click **Restore from Backup…** to select a `.tar.gz` archive. OrderRestro safely stops the backend/web processes, restores PostgreSQL (`pg_restore --clean --if-exists`) and `uploads/`, preserves your existing `backend.env` secrets, and restarts the server.

---

## 3. Manual CLI Backup & Restore (macOS & Windows)

### macOS
```bash
APP_SUPPORT="$HOME/Library/Application Support/OrderRestro/server"
PG_BIN="/Applications/OrderRestro.app/Contents/Resources/server/postgres/bin"

# Backup (while server is running)
"$PG_BIN/pg_dump" -h 127.0.0.1 -p 55432 -U orderrestro -Fc -f ~/Desktop/orderrestro.dump orderrestro
tar -czf ~/Desktop/orderrestro-uploads.tar.gz -C "$APP_SUPPORT" uploads

# Restore (stop backend/web first via Server & Network Status -> Stop)
"$PG_BIN/pg_restore" -h 127.0.0.1 -p 55432 -U orderrestro -d orderrestro --clean --if-exists --no-owner ~/Desktop/orderrestro.dump
```

### Windows (PowerShell)
```powershell
$ServerDir = "$env:LOCALAPPDATA\OrderRestro\server"
$PgBin = "$ServerDir\server-runtime\postgres\bin"

# Backup (while server is running)
& "$PgBin\pg_dump.exe" -h 127.0.0.1 -p 55432 -U orderrestro -Fc -f "$env:USERPROFILE\Desktop\orderrestro.dump" orderrestro
Compress-Archive -Path "$ServerDir\uploads" -DestinationPath "$env:USERPROFILE\Desktop\orderrestro-uploads.zip" -Force
```

---

## 4. Upgrading Without Data Loss

- **macOS**: Drag the new `OrderRestro.app` into `/Applications` and replace the old app. Your database, uploads, and `backend.env` in `~/Library/Application Support/OrderRestro/` remain untouched, and pending Prisma migrations run automatically on launch.
- **Windows**: Install the newer `.msix` package (or update from Microsoft Store). `%LOCALAPPDATA%\OrderRestro\` is preserved across MSIX in-place upgrades, and pending migrations run automatically on launch.
