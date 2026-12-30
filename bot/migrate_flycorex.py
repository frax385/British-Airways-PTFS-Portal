import argparse
import os
import sqlite3
import tempfile
import zipfile
from pathlib import Path

from dotenv import load_dotenv
from supabase import create_client

load_dotenv(Path(__file__).with_name(".env"))


def open_legacy_database(source):
    source = Path(source).expanduser().resolve()
    if zipfile.is_zipfile(source):
        archive = zipfile.ZipFile(source)
        try:
            data = archive.read("data/flycorex.sqlite3")
        except KeyError as error:
            archive.close()
            raise RuntimeError("The ZIP does not contain data/flycorex.sqlite3.") from error
        directory = tempfile.TemporaryDirectory(prefix="flycorex-migration-")
        database_path = Path(directory.name) / "flycorex.sqlite3"
        database_path.write_bytes(data)
        connection = sqlite3.connect(f"file:{database_path.as_posix()}?mode=ro", uri=True)
        return connection, (archive.close, directory.cleanup)
    if not source.is_file():
        raise FileNotFoundError(f"SQLite source does not exist: {source}")
    return sqlite3.connect(f"file:{source.as_posix()}?mode=ro", uri=True), ()


def legacy_rows(connection, table):
    tables = {
        row[0]
        for row in connection.execute("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'")
    }
    if table not in tables:
        return []
    connection.row_factory = sqlite3.Row
    return [dict(row) for row in connection.execute(f'SELECT * FROM "{table}"')]


def source_key(table, row):
    if table == "flights":
        return str(row.get("flight_id") or row.get("id") or "")
    if table == "bookings":
        return f"{row.get('flight_id', '')}:{row.get('member_id', '')}"
    return str(row.get("id") or "")


def map_flight(row):
    required = {"origin", "destination", "aircraft", "departure_at"}
    if not required.issubset(row):
        return None
    legacy_id = str(row.get("flight_id") or row.get("id") or "")
    if not legacy_id:
        return None
    status = str(row.get("status") or "open").lower()
    status_map = {
        "open": "Scheduled", "active": "Scheduled", "scheduled": "Scheduled", "boarding": "Boarding",
        "departing": "Departing", "in air": "In Air", "landed": "Landed",
        "closed": "Ended", "ended": "Ended", "complete": "Ended", "completed": "Ended",
        "cancelled": "Canceled", "canceled": "Canceled",
    }
    mapped_status = status_map.get(status, "Scheduled")
    return {
        "legacy_flycorex_id": legacy_id,
        "flight_number": str(row.get("flight_number") or row.get("flight_name") or f"Flight {legacy_id}"),
        "route_code": str(row.get("route_code") or ""),
        "aircraft_arrival_time": str(row.get("aircraft_arrival_time") or row.get("plane_arrival") or ""),
        "origin": str(row["origin"]),
        "destination": str(row["destination"]),
        "aircraft": str(row["aircraft"]),
        "required_license": str(row.get("required_license") or row["aircraft"]),
        "departure_at": str(row["departure_at"]),
        "flight_date": str(row.get("date") or row.get("flight_date") or ""),
        "display_time": str(row.get("time") or row.get("boarding_time") or ""),
        "gate": str(row.get("gate") or ""),
        "boarding_begins": str(row.get("boarding_begins") or ""),
        "boarding_ends": str(row.get("boarding_ends") or ""),
        "status": mapped_status,
        "passenger_capacity": int(row.get("capacity") or 100),
        "host_info": str(row.get("flight_description") or ""),
        "discord_guild_id": str(row.get("guild_id") or "") or None,
        "discord_channel_id": str(row.get("channel_id") or "") or None,
        "discord_message_id": str(row.get("message_id") or "") or None,
        "legacy_payload": row,
    }


def main():
    parser = argparse.ArgumentParser(description="Archive and import compatible FlyCoreX SQLite records.")
    parser.add_argument("source", help="Path to sorce.zip or an extracted flycorex.sqlite3")
    parser.add_argument("--dry-run", action="store_true", help="Report what would be archived/imported without writing.")
    args = parser.parse_args()

    connection, cleanup = open_legacy_database(args.source)
    try:
        old = {table: legacy_rows(connection, table) for table in ("flights", "bookings", "audit_log")}
    finally:
        connection.close()
        for cleanup_resource in cleanup:
            cleanup_resource()
    old["bookings"].sort(key=lambda row: (
        str(row.get("flight_id") or ""),
        str(row.get("created_at") or ""),
        str(row.get("member_id") or ""),
    ))

    flight_map = {source_key("flights", row): map_flight(row) for row in old["flights"]}
    compatible_flights = {key: value for key, value in flight_map.items() if key and value}
    print(
        "Legacy records: "
        + ", ".join(f"{table}={len(rows)}" for table, rows in old.items())
        + f"; compatible flights={len(compatible_flights)}"
    )
    if args.dry_run:
        print("Dry run complete; no Supabase data was changed.")
        return

    url = os.getenv("SUPABASE_URL")
    key = os.getenv("SUPABASE_SERVICE_ROLE_KEY")
    if not url or not key:
        raise RuntimeError("Set SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY in the environment or bot/.env.")
    client = create_client(url, key)
    for table, rows in old.items():
        archives = [
            {"source_table": table, "source_key": source_key(table, row), "payload": row}
            for row in rows
            if source_key(table, row)
        ]
        if archives:
            client.table("flycorex_migration_archive").upsert(
                archives, on_conflict="source_table,source_key"
            ).execute()

    imported_flights = {}
    for legacy_id, mapped in compatible_flights.items():
        response = (
            client.table("flights")
            .upsert(mapped, on_conflict="legacy_flycorex_id", default_to_null=False)
            .select("id")
            .execute()
        )
        imported_flights[legacy_id] = response.data[0]["id"]

    imported_bookings = 0
    seat_indexes = {}
    occupied_seats = {}
    for row in old["bookings"]:
        legacy_id = str(row.get("flight_id") or "")
        flight_id = imported_flights.get(legacy_id)
        if not flight_id:
            continue
        users = (
            client.table("users")
            .select("id")
            .eq("discord_user_id", str(row.get("member_id") or ""))
            .limit(1)
            .execute()
            .data
        )
        if not users:
            continue
        occupied = occupied_seats.setdefault(flight_id, set())
        seat_number = str(row.get("seat_number") or "").strip()
        if not seat_number or seat_number in occupied:
            seat_index = seat_indexes.get(flight_id, 0)
            while True:
                seat_number = f"{seat_index // 6 + 1}{'ABCDEF'[seat_index % 6]}"
                seat_index += 1
                if seat_number not in occupied:
                    break
            seat_indexes[flight_id] = seat_index
        occupied.add(seat_number)
        flight_status = compatible_flights[legacy_id]["status"]
        booking_status = "Flown" if flight_status in ("Landed", "Ended") else "Refunded" if flight_status == "Canceled" else "Booked"
        booking = {
            "flight_id": flight_id,
            "user_id": users[0]["id"],
            "ticket_class": str(row.get("class_name") or "Economy"),
            "seat_number": seat_number,
            "status": booking_status,
        }
        if row.get("created_at"):
            booking["booked_at"] = str(row["created_at"])
        client.table("bookings").upsert(booking, on_conflict="flight_id,user_id", default_to_null=False).execute()
        imported_bookings += 1

    print(
        f"Migration complete: archived {sum(map(len, old.values()))} legacy records, "
        f"imported {len(imported_flights)} compatible flights and {imported_bookings} linked bookings."
    )
    print("Incompatible or unlinked records remain available in flycorex_migration_archive for manual mapping.")


if __name__ == "__main__":
    main()
