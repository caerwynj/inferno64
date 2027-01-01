#!/bin/sh
# Seed /usr/inferno/homelab.db (SQLite3) with Car Fleet & House Maintenance
# tables populated from Obsidian notes `Car Fleet.md` & `Maintenance of everything.md`.
# Idempotent: safe to re-run without duplicating rows.
set -eu

DB="${1:-/home/caerwyn/inferno64/usr/inferno/homelab.db}"

python3 - "$DB" <<'EOF'
import sqlite3, sys

db_path = sys.argv[1]
con = sqlite3.connect(db_path)
cur = con.cursor()

cur.executescript("""
CREATE TABLE IF NOT EXISTS vehicles (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL UNIQUE,
    year INTEGER,
    make TEXT,
    model TEXT,
    odometer INTEGER,
    notes TEXT
);

CREATE TABLE IF NOT EXISTS vehicle_intervals (
    id INTEGER PRIMARY KEY,
    vehicle_id INTEGER NOT NULL REFERENCES vehicles(id),
    task TEXT NOT NULL,
    interval_miles INTEGER,
    interval_months INTEGER,
    last_done_date TEXT,
    last_done_miles INTEGER,
    UNIQUE(vehicle_id, task)
);

CREATE TABLE IF NOT EXISTS service_log (
    id INTEGER PRIMARY KEY,
    vehicle_id INTEGER NOT NULL REFERENCES vehicles(id),
    service_date TEXT NOT NULL,
    odometer INTEGER,
    task TEXT NOT NULL,
    cost REAL DEFAULT 0,
    notes TEXT
);

CREATE TABLE IF NOT EXISTS appliances (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL UNIQUE,
    category TEXT,
    manual_path TEXT,
    status TEXT DEFAULT 'ok',
    notes TEXT
);

CREATE TABLE IF NOT EXISTS maintenance_tasks (
    id INTEGER PRIMARY KEY,
    area TEXT NOT NULL,
    task TEXT NOT NULL,
    status TEXT DEFAULT 'open',
    due_date TEXT,
    notes TEXT,
    UNIQUE(area, task)
);

CREATE TABLE IF NOT EXISTS parts_inventory (
    id INTEGER PRIMARY KEY,
    item TEXT NOT NULL UNIQUE,
    qty INTEGER DEFAULT 0,
    for_asset TEXT,
    notes TEXT
);
""")

vehicles = [
    ("2007 Lexus ES 350", 2007, "Lexus", "ES 350", 127000, "3.5L V6; oil change 11/10/2026 @ 127k, inspection 11/26"),
    ("2012 Mazda CX-9", 2012, "Mazda", "CX-9", 166000, "3.7L V6"),
    ("2015 Mazda MX-5", 2015, "Mazda", "MX-5 Miata", 59000, "2.0L manual"),
    ("2017 Mazda 6", 2017, "Mazda", "6", 114000, ""),
    ("2021 Lexus NX 300", 2021, "Lexus", "NX 300", 0, ""),
]
for v in vehicles:
    cur.execute("INSERT OR IGNORE INTO vehicles(name,year,make,model,odometer,notes) VALUES (?,?,?,?,?,?)", v)

vid = {r[1]: r[0] for r in cur.execute("SELECT id, name FROM vehicles")}

intervals = [
    ("2007 Lexus ES 350", "Oil & Filter (Synthetic)", 10000, 12, "2026-11-10", 127000),
    ("2007 Lexus ES 350", "Tire Rotation", 5000, 6, None, None),
    ("2007 Lexus ES 350", "Engine & Cabin Air Filters", 30000, 36, None, None),
    ("2007 Lexus ES 350", "Brake Fluid", 30000, 36, None, None),
    ("2007 Lexus ES 350", "Engine Coolant", 50000, 60, None, None),
    ("2007 Lexus ES 350", "Spark Plugs", 120000, None, None, None),
    ("2012 Mazda CX-9", "Oil & Filter", 5000, 6, None, None),
    ("2012 Mazda CX-9", "Tire Rotation", 5000, 6, None, None),
    ("2012 Mazda CX-9", "AWD Transfer Case & Rear Diff Fluid", 60000, None, None, None),
    ("2012 Mazda CX-9", "Spark Plugs", 90000, None, None, None),
    ("2015 Mazda MX-5", "Oil & Filter", 5000, 6, None, None),
    ("2015 Mazda MX-5", "Manual Trans & Diff Fluid", 45000, None, None, None),
    ("2015 Mazda MX-5", "Spark Plugs", 75000, None, None, None),
]
for name, task, mi, mo, ld, lm in intervals:
    cur.execute("""INSERT OR IGNORE INTO vehicle_intervals(vehicle_id,task,interval_miles,interval_months,last_done_date,last_done_miles)
                   VALUES (?,?,?,?,?,?)""", (vid[name], task, mi, mo, ld, lm))

appliances = [
    ("Water heater", "HVAC/Plumbing"), ("Furnace 1", "HVAC/Plumbing"), ("Furnace 2", "HVAC/Plumbing"),
    ("AC 1", "HVAC/Plumbing"), ("AC 2", "HVAC/Plumbing"),
    ("Fridge", "Kitchen"), ("Oven", "Kitchen"), ("Microwave", "Kitchen"), ("Stovetop", "Kitchen"),
    ("Washing machine", "Laundry"), ("Dryer", "Laundry"),
    ("Pool Heater", "Pool"), ("Pool Filter", "Pool"), ("Pool Pump", "Pool"),
    ("Grandfather clock", "Home"), ("Yamaha Hi-fi receiver", "Audio"), ("Yamaha Reface CP", "Audio"),
    ("Lawn mower", "Outdoor"), ("Snow blower", "Outdoor"), ("Weed wacker", "Outdoor"),
]
for nm, cat in appliances:
    cur.execute("INSERT OR IGNORE INTO appliances(name,category) VALUES (?,?)", (nm, cat))

tasks = [
    ("House", "Roof moss treatment", "open"),
    ("House", "Gutters screw into wall & seal leaks (300 ft)", "open"),
    ("House", "Replace rotten corner wood & rot protection", "open"),
    ("House", "Laundry room door jamb repair", "open"),
    ("Garden", "Seal coating on pool deck", "open"),
    ("Mechanical", "Lawn mower service & winterize gas", "open"),
    ("Mechanical", "Snow blower seasonal service", "open"),
    ("Mechanical", "Lexus driver-side fog light & headlight", "open"),
    ("Mechanical", "MX-5 wash, wax & rust protection", "open"),
]
for area, task, st in tasks:
    cur.execute("INSERT OR IGNORE INTO maintenance_tasks(area,task,status) VALUES (?,?,?)", (area, task, st))

parts = [
    ("Snow blower spark plug", 1, "Snow blower", "Keep spare on hand"),
]
for it, qty, asset, notes in parts:
    cur.execute("INSERT OR IGNORE INTO parts_inventory(item,qty,for_asset,notes) VALUES (?,?,?,?)", (it, qty, asset, notes))

con.commit()
counts = {t: cur.execute(f"SELECT count(*) FROM {t}").fetchone()[0]
          for t in ("vehicles", "vehicle_intervals", "appliances", "maintenance_tasks", "parts_inventory")}
print("Seeded", db_path, counts)
EOF
