# Skill: Car Fleet & House Maintenance Tracker (`homelab.db`)

Structured maintenance records live in `/usr/inferno/homelab.db` (SQLite3, browsable in `!Sqlite`), seeded from your Obsidian `Car Fleet.md` and `Maintenance of everything.md` notes.

## Tables
- `vehicles(id, name, year, make, model, odometer, notes)`
- `vehicle_intervals(id, vehicle_id, task, interval_miles, interval_months, last_done_date, last_done_miles)`
- `service_log(id, vehicle_id, service_date, odometer, task, cost, notes)`
- `appliances(id, name, category, manual_path, status, notes)`
- `maintenance_tasks(id, area, task, status, due_date, notes)`
- `parts_inventory(id, item, qty, for_asset, notes)`

## Common Queries (via `sqlite3 /usr/inferno/homelab.db`)
- Check upcoming/due vehicle services:
  ```sh
  sqlite3 /usr/inferno/homelab.db "SELECT v.name, v.odometer, i.task, i.interval_miles, i.last_done_date, i.last_done_miles FROM vehicle_intervals i JOIN vehicles v ON v.id=i.vehicle_id ORDER BY v.name;"
  ```
- Log a completed vehicle service and update odometer:
  ```sh
  sqlite3 /usr/inferno/homelab.db "INSERT INTO service_log(vehicle_id,service_date,odometer,task,notes) VALUES (1,'2027-01-15',132000,'Tire Rotation','rotated all 4'); UPDATE vehicles SET odometer=132000 WHERE id=1;"
  ```
- List open house & mechanical maintenance tasks:
  ```sh
  sqlite3 /usr/inferno/homelab.db "SELECT id, area, task, status FROM maintenance_tasks WHERE status='open' ORDER BY area;"
  ```
- List spare parts on hand or appliances missing service manuals:
  ```sh
  sqlite3 /usr/inferno/homelab.db "SELECT name, category FROM appliances WHERE manual_path IS NULL OR manual_path='';"
  ```
