import asyncio
import logging
import os
from datetime import datetime, timedelta, timezone
from decimal import Decimal, ROUND_HALF_UP
from pathlib import Path
from zoneinfo import ZoneInfo

import discord
from discord import app_commands
from discord.ext import commands, tasks
from dotenv import load_dotenv
from supabase import create_client

load_dotenv(Path(__file__).with_name(".env"))
logging.basicConfig(level=os.getenv("LOG_LEVEL", "INFO"))
log = logging.getLogger("ba-ptfs")

REQUIRED_ENV = (
    "DISCORD_BOT_TOKEN",
    "DISCORD_APPLICATION_ID",
    "DISCORD_GUILD_ID",
    "SUPABASE_URL",
    "SUPABASE_SERVICE_ROLE_KEY",
)
missing = [name for name in REQUIRED_ENV if not os.getenv(name)]
if missing:
    raise RuntimeError(f"Missing required environment variables: {', '.join(missing)}")

supabase = create_client(os.environ["SUPABASE_URL"], os.environ["SUPABASE_SERVICE_ROLE_KEY"])
guild_id = int(os.environ["DISCORD_GUILD_ID"])
poll_seconds = max(5, int(os.getenv("SYNC_POLL_SECONDS", "10")))
intents = discord.Intents.default()
intents.members = True
bot = commands.Bot(
    command_prefix="c!",
    intents=intents,
    application_id=int(os.environ["DISCORD_APPLICATION_ID"]),
)
flight_sync_lock = asyncio.Lock()
flight_event_cleanup_lock = asyncio.Lock()
aircraft_license_sync_lock = asyncio.Lock()
unmanaged_role_failures_cleared = False
FLIGHT_EVENT_START_BUFFER = timedelta(minutes=2)
FLIGHT_EVENT_COVER = Path(__file__).with_name("assets").joinpath("flight_event_cover.png").read_bytes()
AIRCRAFT_LICENSES = (
    "A-350 License",
    "A-320 License",
    "A-380 License",
    "B-747 License",
    "B-787 License",
    "B-777 License",
    "ATR-72 License",
    "DHC-6 License",
    "Concorde License",
)
AIRCRAFT_LICENSE_ROLE_KEYS = tuple(f"license:{license_name}" for license_name in AIRCRAFT_LICENSES)
DISCORD_UNMANAGED_ROLE_KEYS = frozenset({"airport_worker"})


async def execute(query):
    response = await asyncio.to_thread(query.execute)
    return response.data


async def rpc(name, args):
    return await execute(supabase.rpc(name, args))


def clip(value, limit=1000):
    text = str(value or "").strip()
    return text if len(text) <= limit else text[: limit - 1] + "…"


def discord_timestamp(value):
    instant = datetime.fromisoformat(str(value).replace("Z", "+00:00"))
    if instant.tzinfo is None:
        zone = ZoneInfo(os.getenv("FLIGHT_TIMEZONE", "Europe/Belgrade"))
        instant = instant.replace(tzinfo=zone)
    return int(instant.timestamp())


def build_store_products(settings, membership_tier=None):
    unlocks = settings.get("class_unlock_prices") or {}
    tickets = settings.get("ticket_prices") or {}
    charters = settings.get("charter_tickets") or {}
    memberships = settings.get("membership_tiers") or {}
    member_config = memberships.get(membership_tier) or {}
    products = []

    def add(kind, name, title, description, price, discount_percent=0):
        if price is not None:
            original_price = int(price)
            discounted_price = int(
                (Decimal(original_price) * (100 - Decimal(discount_percent)) / 100)
                .quantize(Decimal("1"), rounding=ROUND_HALF_UP)
            )
            products.append(
                {
                    "kind": kind,
                    "name": name,
                    "title": title,
                    "description": description,
                    "price": discounted_price,
                    "original_price": original_price,
                }
            )

    ordered = (
        ("ticket", "Economy", "Economy Class - Ticket", "Use this ticket to book an Economy flight. Expires in 7 days if unused.", tickets.get("Economy")),
        ("unlock", "Economy", "Economy Class", "Basic cabin access; unlocks the ability to buy Economy tickets. One-time purchase.", unlocks.get("Economy")),
        ("ticket", "Premium Economy", "Premium Economy Class - Ticket", "Use this ticket to book a Premium Economy flight. Expires in 7 days if unused.", tickets.get("Premium Economy")),
        ("ticket", "Business", "Business Class - Ticket", "Use this ticket to book a Business flight. Expires in 7 days if unused.", tickets.get("Business")),
        ("unlock", "Premium Economy", "Premium Economy", "More legroom and upgraded service; unlocks Premium Economy tickets. One-time purchase.", unlocks.get("Premium Economy")),
        ("ticket", "First Class", "First Class - Ticket", "Use this ticket to book a First Class flight. Expires in 7 days if unused.", tickets.get("First Class")),
        ("charter", "Diamond DA50", "Private jet booking - Diamond DA50", "Use this charter ticket to request a Diamond DA50 flight. Expires in 14 days if unused.", charters.get("Diamond DA50")),
        ("unlock", "Business", "Business Class", "Premium cabin access; unlocks Business tickets. One-time purchase.", unlocks.get("Business")),
        ("unlock", "Private Jet Exclusive", "Private Jet Exclusive Class", "Unlocks the ability to buy private-jet charter tickets. One-time purchase.", unlocks.get("Private Jet Exclusive")),
        ("charter", "Cessna 402", "Private jet booking - Cessna 402", "Use this charter ticket to request a Cessna 402 flight. Expires in 14 days if unused.", charters.get("Cessna 402")),
        ("unlock", "First Class", "First Class", "Luxury cabin access; unlocks First Class tickets. One-time purchase.", unlocks.get("First Class")),
        ("charter", "Cirrus Vision SF50", "Private jet booking - Cirrus Vision SF50", "Use this charter ticket to request a Cirrus Vision SF50 flight. Expires in 14 days if unused.", charters.get("Cirrus Vision SF50")),
        ("charter", "Bombardier Learjet", "Private jet booking - Bombardier Learjet", "Use this charter ticket to request a Learjet flight. Expires in 14 days if unused.", charters.get("Bombardier Learjet")),
        ("charter", "Luxury B787", "Private jet booking - Luxury B787", "Use this charter ticket to request a Luxury B787 flight. Expires in 14 days if unused.", charters.get("Luxury B787")),
        ("charter", "Luxury A350", "Private jet booking - Luxury A350", "Use this charter ticket to request a Luxury A350 flight. Expires in 14 days if unused.", charters.get("Luxury A350")),
    )
    for kind, name, title, description, price in ordered:
        discount = 0
        if kind == "ticket":
            discount = member_config.get("ticket_discount_percent", 0)
            expiry = member_config.get("class_ticket_expiry_days", 7)
            description = f"Use one ticket to book an {name} flight. Expires after {int(expiry)} days if unused."
        elif kind == "charter":
            discount = member_config.get("charter_discount_percent", 0)
            expiry = member_config.get("charter_ticket_expiry_days", 14)
            description = f"Use one charter ticket to request a {name} flight. Expires after {int(expiry)} days if unused."
        add(kind, name, title, description, price, discount)

    names = {
        "frequent_flyer": "Frequent Flyer",
        "executive_club": "Executive Club",
        "vip_member_status": "VIP Member Status",
    }
    for key, title in names.items():
        tier = memberships.get(key) or {}
        text = f"{int(tier.get('duration_days', 30))}-day membership."
        if tier.get("reward_amount"):
            text += (
                f" Claim £{int(tier['reward_amount']):,} every "
                f"{int(tier['reward_interval_hours'])} hours, capped at "
                f"£{int(tier['reward_cap']):,} per membership."
            )
        add("membership", key, title, text, tier.get("price"))
    return products


class StoreBuyButton(discord.ui.Button):
    def __init__(self, product, index):
        super().__init__(
            label=f"Buy {product['title']}"[:80],
            style=discord.ButtonStyle.success,
            row=index // 4,
        )
        self.product = product

    async def callback(self, interaction):
        await interaction.response.defer(ephemeral=True)
        try:
            await rpc(
                "bot_purchase_store_item",
                {
                    "discord_id": str(interaction.user.id),
                    "item_name": self.product["name"],
                    "item_kind": self.product["kind"],
                },
            )
        except Exception as error:
            return await interaction.followup.send(
                f"Purchase failed: {clip(error, 1500)}", ephemeral=True
            )
        await interaction.followup.send(
            f"Purchased **{self.product['title']}** for **£{self.product['price']:,}**.",
            ephemeral=True,
        )


class StorePageButton(discord.ui.Button):
    def __init__(self, direction, disabled, row=4):
        super().__init__(
            label="Previous" if direction < 0 else "Next",
            style=discord.ButtonStyle.secondary,
            disabled=disabled,
            row=row,
        )
        self.direction = direction

    async def callback(self, interaction):
        self.view.page += self.direction
        self.view.refresh()
        await interaction.response.edit_message(embed=self.view.make_embed(), view=self.view)


class StoreView(discord.ui.View):
    def __init__(self, owner_id, products):
        super().__init__(timeout=180)
        self.owner_id = owner_id
        self.products = products
        self.pages = [products[index:index + 7] for index in range(0, len(products), 7)] or [[]]
        self.page = 0
        self.refresh()

    def refresh(self):
        self.clear_items()
        for index, product in enumerate(self.pages[self.page]):
            self.add_item(StoreBuyButton(product, index))
        if len(self.pages) > 1:
            self.add_item(StorePageButton(-1, self.page == 0))
            self.add_item(StorePageButton(1, self.page == len(self.pages) - 1))

    def make_embed(self):
        embed = discord.Embed(
            title="Store",
            description="Click an item button below to purchase it. Unused tickets expire after their listed period.",
            color=0x2874A6,
        )
        for product in self.pages[self.page]:
            embed.add_field(
                name=f"{product['title']} · £{product['price']:,}",
                value=product["description"],
                inline=False,
            )
        embed.set_footer(text=f"Page {self.page + 1}/{len(self.pages)} · British Airways PTFS")
        return embed

    async def interaction_check(self, interaction):
        if interaction.user.id != self.owner_id:
            await interaction.response.send_message("Run `/store` to open your own store.", ephemeral=True)
            return False
        return True


def parse_departure(date_text, time_text):
    date_formats = ("%Y-%m-%d", "%d/%m/%Y", "%m/%d/%Y", "%d %B %Y", "%d %b %Y")
    time_formats = ("%H:%M", "%I:%M %p")
    parsed_date = parsed_time = None
    for pattern in date_formats:
        try:
            parsed_date = datetime.strptime(date_text.strip(), pattern).date()
            break
        except ValueError:
            pass
    for pattern in time_formats:
        try:
            parsed_time = datetime.strptime(time_text.strip(), pattern).time()
            break
        except ValueError:
            pass
    if parsed_date is None or parsed_time is None:
        raise ValueError("Use a supported date (YYYY-MM-DD or DD/MM/YYYY) and time (24-hour HH:MM or 12-hour AM/PM).")
    zone = ZoneInfo(os.getenv("FLIGHT_TIMEZONE", "Europe/Belgrade"))
    return datetime.combine(parsed_date, parsed_time, tzinfo=zone).isoformat()


def parse_event_start(flight):
    zone = ZoneInfo(os.getenv("FLIGHT_TIMEZONE", "Europe/Belgrade"))
    departure = None
    departure_text = str(flight.get("departure_at") or "").strip()
    if departure_text:
        try:
            departure = datetime.fromisoformat(departure_text.replace("Z", "+00:00"))
            if departure.tzinfo is None:
                departure = departure.replace(tzinfo=zone)
            departure = departure.astimezone(zone)
        except ValueError:
            departure = None

    boarding = str(flight.get("boarding_begins") or "").strip()
    if boarding:
        try:
            start = datetime.fromisoformat(boarding.replace("Z", "+00:00"))
            if start.tzinfo is None:
                start = start.replace(tzinfo=zone)
            return start.astimezone(zone)
        except ValueError:
            for pattern in ("%H:%M", "%I:%M %p"):
                try:
                    boarding_time = datetime.strptime(boarding, pattern).time()
                    if departure is not None:
                        return datetime.combine(departure.date(), boarding_time, tzinfo=zone)
                    for date_pattern in ("%Y-%m-%d", "%d/%m/%Y", "%m/%d/%Y", "%d %B %Y", "%d %b %Y"):
                        try:
                            flight_date = datetime.strptime(str(flight.get("flight_date") or "").strip(), date_pattern).date()
                            return datetime.combine(flight_date, boarding_time, tzinfo=zone)
                        except ValueError:
                            pass
                    break
                except ValueError:
                    pass
    if departure is None:
        raise ValueError(f"Flight {flight.get('id')} has no valid scheduled departure time.")
    return departure


async def get_role_map():
    app_roles = await execute(
        supabase.table("app_roles")
        .select("role_key,display_name,discord_role_id,employee_role,membership_role")
        .or_("employee_role.eq.true,membership_role.eq.true")
    )
    app_roles = [item for item in app_roles if item["role_key"] not in DISCORD_UNMANAGED_ROLE_KEYS]
    managed_role_keys = {item["role_key"] for item in app_roles}
    employee_role_keys = {item["role_key"] for item in app_roles if item.get("employee_role")}
    ranks, settings = await asyncio.gather(
        execute(
            supabase.table("ranks")
            .select("id,rank_key,display_name,department_key,discord_role_id,sort_order")
            .in_("department_key", sorted(employee_role_keys))
        ) if employee_role_keys else asyncio.sleep(0, result=[]),
        execute(
            supabase.table("system_settings")
            .select("setting_key,setting_value")
            .in_("setting_key", ["discord_role_ids", "discord_role_names"])
        ),
    )
    ranks = [item for item in ranks if item.get("department_key") in employee_role_keys]
    managed_role_keys.update(f"rank:{item['rank_key']}" for item in ranks)
    employee_role_keys.update(f"rank:{item['rank_key']}" for item in ranks)
    license_role_keys = {f"license:{license_name}" for license_name in AIRCRAFT_LICENSES}
    managed_role_keys.update(license_role_keys)
    employee_role_keys.update(license_role_keys)
    settings_by_key = {row["setting_key"]: row["setting_value"] for row in settings}
    role_ids = {
        str(key): str(value)
        for key, value in settings_by_key.get("discord_role_ids", {}).items()
        if value and key in managed_role_keys
    }
    role_names = {
        str(key): str(value)
        for key, value in settings_by_key.get("discord_role_names", {}).items()
        if value and key in managed_role_keys
    }
    for item in app_roles:
        role_key = item["role_key"]
        if item.get("discord_role_id"):
            role_ids[role_key] = str(item["discord_role_id"])
        elif role_key not in role_names:
            role_names[role_key] = str(item["display_name"])
    for item in ranks:
        role_key = f"rank:{item['rank_key']}"
        if item.get("discord_role_id"):
            role_ids[role_key] = str(item["discord_role_id"])
        elif role_key not in role_names:
            role_names[role_key] = str(item["display_name"])
    for license_name in AIRCRAFT_LICENSES:
        role_key = f"license:{license_name}"
        if role_key not in role_ids and role_key not in role_names:
            role_names[role_key] = license_name
    return role_ids, role_names, ranks, managed_role_keys, employee_role_keys


async def get_access_role_map():
    access_keys = {"flight_host", "full_admin"}
    app_roles, settings = await asyncio.gather(
        execute(
            supabase.table("app_roles")
            .select("role_key,display_name,discord_role_id")
            .in_("role_key", sorted(access_keys))
        ),
        execute(
            supabase.table("system_settings")
            .select("setting_key,setting_value")
            .in_("setting_key", ["discord_role_ids", "discord_role_names"])
        ),
    )
    settings_by_key = {row["setting_key"]: row["setting_value"] for row in settings}
    role_ids = {
        key: str(value)
        for key, value in settings_by_key.get("discord_role_ids", {}).items()
        if key in access_keys and value
    }
    role_names = {
        key: str(value)
        for key, value in settings_by_key.get("discord_role_names", {}).items()
        if key in access_keys and value
    }
    for item in app_roles:
        if item.get("discord_role_id"):
            role_ids[item["role_key"]] = str(item["discord_role_id"])
        elif item["role_key"] not in role_names:
            role_names[item["role_key"]] = str(item["display_name"])
    return role_ids, role_names


def resolve_role(guild, role_key, role_ids, role_names):
    role_id = role_ids.get(role_key)
    if role_id:
        try:
            role = guild.get_role(int(role_id))
        except ValueError as error:
            raise RuntimeError(f"Configured Discord role ID for {role_key} is invalid.") from error
        if role is None:
            raise RuntimeError(f"Discord role ID {role_id} for {role_key} does not exist in this server.")
        return role
    role_name = role_names.get(role_key)
    if not role_name:
        raise RuntimeError(f"No Discord role ID or name configured for {role_key}.")
    matches = [role for role in guild.roles if role.name.casefold() == role_name.casefold()]
    if not matches:
        raise RuntimeError(f"Discord role named {role_name!r} does not exist in this server.")
    if len(matches) > 1:
        raise RuntimeError(f"Discord has multiple roles named {role_name!r}; configure its role ID.")
    return matches[0]


async def role_is_desired(role_key, user_id, user, roles, ranks, role_ids, role_names):
    if role_key in ("vip", "executive_club"):
        memberships = await execute(
            supabase.table("vip_memberships")
            .select("membership_tier")
            .eq("user_id", user_id)
            .gt("expires_at", datetime.now(timezone.utc).isoformat())
            .order("expires_at", desc=True)
            .limit(1)
        )
        return bool(memberships and (
            (role_key == "vip" and memberships[0]["membership_tier"] == "vip_member_status")
            or (role_key == "executive_club" and memberships[0]["membership_tier"] == "executive_club")
        ))
    if role_key.startswith("license:"):
        license_name = role_key[len("license:"):]
        licenses = await execute(
            supabase.table("aircraft_licenses")
            .select("aircraft")
            .eq("user_id", user_id)
            .eq("aircraft", license_name)
            .limit(1)
        )
        return bool(licenses)
    if role_key.startswith("rank:"):
        rank_key = role_key[5:]
        rank = next((item for item in ranks if item["rank_key"] == rank_key), None)
        if rank is None:
            return False
        has_rank = rank["id"] == user.get("rank_id")
        department_key = rank.get("department_key") or ""
        is_shared_role = role_ids.get(role_key) == role_ids.get(department_key) if role_ids.get(role_key) and role_ids.get(department_key) else (
            role_names.get(role_key) == role_names.get(department_key) if role_names.get(role_key) and role_names.get(department_key) else False
        )
        has_department = any(
            (row.get("app_roles") or {}).get("role_key") == department_key for row in roles
        )
        return has_rank or (is_shared_role and has_department)

    return any((row.get("app_roles") or {}).get("role_key") == role_key for row in roles)


async def sync_role_job(guild, job, role_ids, role_names, ranks):
    users = await execute(
        supabase.table("users").select("discord_user_id,rank_id").eq("id", job["user_id"]).limit(1)
    )
    if not users or not users[0].get("discord_user_id"):
        raise RuntimeError("The user has not linked a Discord account.")
    user = users[0]
    roles = await execute(
        supabase.table("user_roles").select("app_roles(role_key)").eq("user_id", job["user_id"])
    )
    member = guild.get_member(int(user["discord_user_id"]))
    if member is None:
        member = await guild.fetch_member(int(user["discord_user_id"]))
    role = resolve_role(guild, job["role_key"], role_ids, role_names)
    should_have = await role_is_desired(
        job["role_key"], job["user_id"], user, roles, ranks, role_ids, role_names
    )
    if job["action"] == "add":
        should_have = True
    elif job["action"] == "remove":
        should_have = False
    if should_have and role not in member.roles:
        await member.add_roles(role, reason="British Airways PTFS portal role sync")
    elif not should_have and role in member.roles:
        await member.remove_roles(role, reason="British Airways PTFS portal role sync")


async def drain_role_queue():
    global unmanaged_role_failures_cleared
    stale_before = datetime.utcnow().replace(microsecond=0).isoformat() + "+00:00"
    await execute(
        supabase.table("role_sync_queue")
        .update({"status": "pending", "processing_at": None})
        .eq("status", "processing")
        .lt("processing_at", stale_before)
    )
    sync_state = await execute(
        supabase.table("bot_heartbeats")
        .select("aircraft_license_sync_completed")
        .eq("bot_key", "primary")
        .limit(1)
    )
    license_sync_completed = bool(
        sync_state and sync_state[0].get("aircraft_license_sync_completed")
    )
    if DISCORD_UNMANAGED_ROLE_KEYS and not unmanaged_role_failures_cleared:
        await execute(
            supabase.table("role_sync_queue")
            .update(
                {
                    "status": "done",
                    "processing_at": None,
                    "processed_at": datetime.utcnow().isoformat(),
                    "error_message": None,
                }
            )
            .in_("role_key", sorted(DISCORD_UNMANAGED_ROLE_KEYS))
            .eq("status", "failed")
        )
        unmanaged_role_failures_cleared = True
    jobs_query = (
        supabase.table("role_sync_queue")
        .select("id,user_id,role_key,action,attempts")
        .eq("status", "pending")
        .order("id")
        .limit(30)
    )
    if not license_sync_completed:
        jobs_query = jobs_query.not_.in_("role_key", list(AIRCRAFT_LICENSE_ROLE_KEYS))
    jobs = await execute(jobs_query)
    if not jobs:
        return
    guild = bot.get_guild(guild_id) or await bot.fetch_guild(guild_id)
    role_ids, role_names, ranks, managed_role_keys, _ = await get_role_map()
    for job in jobs:
        if job["role_key"] in AIRCRAFT_LICENSE_ROLE_KEYS and not license_sync_completed:
            continue
        claimed = await execute(
            supabase.table("role_sync_queue")
            .update({"status": "processing", "processing_at": datetime.utcnow().isoformat(), "attempts": job["attempts"] + 1})
            .eq("id", job["id"])
            .eq("status", "pending")
            .select("id")
        )
        if not claimed:
            continue
        if job["role_key"] not in managed_role_keys:
            log.info("Ignoring non-employee role sync job %s for %s", job["id"], job["role_key"])
            await execute(
                supabase.table("role_sync_queue")
                .update(
                    {
                        "status": "done",
                        "processing_at": None,
                        "processed_at": datetime.utcnow().isoformat(),
                        "error_message": None,
                    }
                )
                .eq("id", job["id"])
            )
            continue
        try:
            await sync_role_job(guild, job, role_ids, role_names, ranks)
            await execute(
                supabase.table("role_sync_queue")
                .update({"status": "done", "processing_at": None, "processed_at": datetime.utcnow().isoformat(), "error_message": None})
                .eq("id", job["id"])
            )
        except Exception as error:
            final = int(job["attempts"]) + 1 >= 5
            log.exception("Role sync job %s failed", job["id"])
            await execute(
                supabase.table("role_sync_queue")
                .update(
                    {
                        "status": "failed" if final else "pending",
                        "processing_at": None,
                        "error_message": str(error)[:1000],
                    }
                )
                .eq("id", job["id"])
            )


async def sync_member_from_discord(member):
    try:
        role_ids, role_names, ranks, _, employee_role_keys = await get_role_map()
        mapped_keys = set(role_ids) | set(role_names)
        employee_mapped_keys = mapped_keys.intersection(employee_role_keys)
        held_keys = []
        for key in employee_mapped_keys:
            if key.startswith("rank:"):
                continue
            role = resolve_role(member.guild, key, role_ids, role_names)
            if role in member.roles:
                held_keys.append(key)
        held_ranks = [
            rank for rank in ranks
            if f"rank:{rank['rank_key']}" in employee_mapped_keys
            and resolve_role(member.guild, f"rank:{rank['rank_key']}", role_ids, role_names) in member.roles
        ]
        rank_name = max(held_ranks, key=lambda item: (item["sort_order"], item["rank_key"]))["rank_key"] if held_ranks else None
        for rank in held_ranks:
            department = rank.get("department_key")
            if department and department in employee_mapped_keys:
                held_keys.append(department)
        if held_ranks:
            if "employee" in employee_mapped_keys:
                held_keys.append("employee")
        await rpc(
            "bot_sync_discord_member",
            {
                "discord_id": str(member.id),
                "role_keys": sorted(set(held_keys)),
                "rank_name": rank_name,
                "managed_role_keys": sorted(employee_mapped_keys),
            },
        )
    except Exception as error:
        if "not linked" not in str(error).lower():
            log.exception("Discord role sync for member %s failed", member.id)


async def sync_member_aircraft_licenses_from_discord(member, role_ids=None, role_names=None):
    if role_ids is None or role_names is None:
        role_ids, role_names, _, _, _ = await get_role_map()
    mapped_keys = set(role_ids) | set(role_names)
    managed_license_keys = sorted(set(AIRCRAFT_LICENSE_ROLE_KEYS).intersection(mapped_keys))
    if len(managed_license_keys) != len(AIRCRAFT_LICENSE_ROLE_KEYS):
        raise RuntimeError("Aircraft license Discord role mappings are incomplete.")
    held_license_keys = [
        key for key in managed_license_keys
        if resolve_role(member.guild, key, role_ids, role_names) in member.roles
    ]
    await rpc(
        "bot_sync_discord_member",
        {
            "discord_id": str(member.id),
            "role_keys": held_license_keys,
            "rank_name": None,
            "managed_role_keys": managed_license_keys,
        },
    )


def build_flight_embed(flight, booked_count=0):
    title = flight["flight_number"]
    if not title.lower().startswith("flight "):
        title = f"Flight {title}"
    route = flight.get("route_code") or f"{flight.get('origin') or '—'} → {flight.get('destination') or '—'}"
    departure_timestamp = discord_timestamp(flight["departure_at"])
    description = (
        f"**💾 Route:** {clip(route, 120)}\n"
        f"**✈️ Plane:** {clip(flight.get('aircraft'), 120)}\n"
        f"**🛡️ Escorts:** {clip(flight.get('escorts'), 120)}\n\n"
        f"**👮 Employees:**\n"
        f"Pilots: {clip(flight.get('pilots'), 120)}\n"
        f"ATC: {clip(flight.get('atc'), 120)}\n"
        f"Ground Ops: {clip(flight.get('ground_ops'), 120)}\n"
        f"Cabin Crew: {clip(flight.get('cabin_crew'), 120)}\n"
        f"Coast Guards: {clip(flight.get('coast_guards'), 120)}\n"
        f"Airport Workers: {clip(flight.get('airport_workers'), 120)}\n\n"
        f"**🛫 From:** {clip(flight.get('origin'), 120)}\n"
        f"**🛬 To:** {clip(flight.get('destination'), 120)}\n"
        f"**🕒 Departure:** <t:{departure_timestamp}:F> · <t:{departure_timestamp}:R>\n"
        f"**CET/CEST input:** {clip(flight.get('display_time'), 40)} · {clip(flight.get('flight_date'), 40)}\n\n"
        "The event invite and Flight Pings announcement follow below. Please indicate interest if you plan to attend. "
        "Assigned employees, please confirm your attendance in your departmental channels."
    )
    embed = discord.Embed(title=clip(title, 256), description=description[:4000], color=0xEB2226)
    embed.add_field(name="Live status", value=clip(flight.get("status", "Scheduled"), 1024), inline=True)
    embed.add_field(name="Booked passengers", value=f"{booked_count}/{flight.get('passenger_capacity', 0)}", inline=True)
    class_availability = flight.get("class_availability") or {}
    available_classes = [
        name for name in ("Economy", "Premium Economy", "Business", "First Class")
        if class_availability.get(name)
    ]
    embed.add_field(name="Available cabins", value=", ".join(available_classes) or "None", inline=False)
    if flight.get("gate"):
        embed.add_field(name="🚪 Gate", value=clip(flight["gate"]), inline=True)
    if flight.get("aircraft_arrival_time"):
        embed.add_field(name="✈️ Plane arrival (CET/CEST)", value=clip(flight["aircraft_arrival_time"]), inline=True)
    if flight.get("boarding_begins"):
        embed.add_field(name="🎫 Boarding begins (CET/CEST)", value=clip(flight["boarding_begins"]), inline=True)
    if flight.get("boarding_ends"):
        embed.add_field(name="🎫 Boarding ends (CET/CEST)", value=clip(flight["boarding_ends"]), inline=True)
    if flight.get("host_info"):
        embed.add_field(name="Flight information", value=clip(flight["host_info"]), inline=False)
    embed.set_footer(text="British Airways PTFS · FlyCoreX Flight Management System")
    return embed


async def get_flight(flight_id):
    rows = await execute(
        supabase.table("flights")
        .select("id,flight_number,route_code,origin,destination,aircraft,aircraft_arrival_time,escorts,pilots,atc,ground_ops,cabin_crew,coast_guards,airport_workers,required_license,departure_at,flight_date,display_time,gate,boarding_begins,boarding_ends,status,passenger_capacity,class_availability,host_info,discord_guild_id,discord_channel_id,discord_message_id,discord_event_id,discord_event_notice_sent")
        .eq("id", flight_id)
        .limit(1)
    )
    if not rows:
        raise RuntimeError("Flight not found.")
    return rows[0]


async def flight_channel(flight):
    channel_id = flight.get("discord_channel_id") or os.getenv("DISCORD_FLIGHT_CHANNEL_ID")
    if not channel_id:
        settings = await execute(
            supabase.table("system_settings").select("setting_value").eq("setting_key", "discord_channel_ids").limit(1)
        )
        channel_id = (settings[0].get("setting_value") or {}).get("flight_host") if settings else None
    if not channel_id:
        raise RuntimeError("Set DISCORD_FLIGHT_CHANNEL_ID or system_settings.discord_channel_ids.flight_host.")
    channel = bot.get_channel(int(channel_id))
    if channel is None:
        channel = await bot.fetch_channel(int(channel_id))
    return channel


async def sync_flight_event(flight):
    guild = bot.get_guild(guild_id)
    if guild is None:
        guild = await bot.fetch_guild(guild_id)

    event = None
    event_id = flight.get("discord_event_id")
    if event_id:
        try:
            event = await guild.fetch_scheduled_event(int(event_id))
        except discord.NotFound:
            event = None

    status = str(flight.get("status") or "").casefold()
    terminal_status = None
    if status == "canceled":
        terminal_status = discord.EventStatus.canceled
    elif status == "ended":
        terminal_status = discord.EventStatus.completed

    if terminal_status is not None:
        if event is not None:
            await event.edit(status=terminal_status)
        return event

    channel_id = os.getenv("DISCORD_FLIGHT_EVENT_CHANNEL_ID")
    if not channel_id:
        raise RuntimeError("DISCORD_FLIGHT_EVENT_CHANNEL_ID must be configured.")
    channel = bot.get_channel(int(channel_id))
    if channel is None:
        channel = await bot.fetch_channel(int(channel_id))
    if channel.guild.id != guild.id or not isinstance(channel, (discord.VoiceChannel, discord.StageChannel)):
        raise RuntimeError("DISCORD_FLIGHT_EVENT_CHANNEL_ID must identify a voice or stage channel in DISCORD_GUILD_ID.")

    planned_start_time = parse_event_start(flight)
    now = datetime.now(timezone.utc)
    start_time = None
    end_time = None
    if planned_start_time > now:
        start_time = planned_start_time
        end_time = start_time + timedelta(minutes=120)
    elif event is None:
        start_time = now + FLIGHT_EVENT_START_BUFFER
        end_time = start_time + timedelta(minutes=120)
        log.info(
            "Flight %s boarding start %s has passed; scheduling its Discord event for %s.",
            flight.get("id"),
            planned_start_time.isoformat(),
            start_time.isoformat(),
        )
    route = flight.get("route_code") or f"{flight.get('origin') or '—'} → {flight.get('destination') or '—'}"
    title = clip(f"{flight.get('flight_number') or 'Flight'} · {route}", 100)
    departure_timestamp = discord_timestamp(flight["departure_at"])
    planned_start_timestamp = int(planned_start_time.timestamp())
    description = clip(
        f"{flight.get('flight_number') or 'Flight'} · {route}. "
        f"Boarding/event starts <t:{planned_start_timestamp}:F> (<t:{planned_start_timestamp}:R>). "
        f"Departure is <t:{departure_timestamp}:F> (<t:{departure_timestamp}:R>).",
        1000,
    )

    if event is not None:
        updates = {"name": title, "description": description, "channel": channel}
        if start_time is not None:
            updates.update({"start_time": start_time, "end_time": end_time})
        if event.cover_image is None:
            updates["image"] = FLIGHT_EVENT_COVER
        await event.edit(**updates)
    else:
        event = await guild.create_scheduled_event(
            name=title,
            description=description,
            channel=channel,
            start_time=start_time,
            end_time=end_time,
            entity_type=discord.EntityType.voice,
            privacy_level=discord.PrivacyLevel.guild_only,
            image=FLIGHT_EVENT_COVER,
        )
        saved_flight = await execute(
            supabase.table("flights")
            .update({"discord_event_id": str(event.id)})
            .eq("id", flight["id"])
            .select("id")
        )
        if not saved_flight:
            await event.delete()
            raise RuntimeError("The flight was deleted before its Discord event could be linked.")
    return event


async def sync_flight_message(flight_id):
    flight = await get_flight(flight_id)
    bookings = await execute(
        supabase.table("bookings").select("id").eq("flight_id", flight_id).eq("status", "Booked")
    )
    event = await sync_flight_event(flight)
    channel = await flight_channel(flight)
    embed = build_flight_embed(flight, len(bookings))
    message = None
    if flight.get("discord_message_id") and flight.get("discord_channel_id") == str(channel.id):
        try:
            message = await channel.fetch_message(int(flight["discord_message_id"]))
        except discord.NotFound:
            message = None
    if message:
        await message.edit(embed=embed)
    else:
        message = await channel.send(embed=embed)
        await execute(
            supabase.table("flights")
            .update(
                {
                    "discord_guild_id": str(message.guild.id),
                    "discord_channel_id": str(channel.id),
                    "discord_message_id": str(message.id),
                }
            )
            .eq("id", flight_id)
        )
    if (
        event is not None
        and not flight.get("discord_event_notice_sent", True)
        and str(flight.get("status") or "").casefold() not in {"canceled", "ended"}
    ):
        ping_role = discord.utils.get(message.guild.roles, name="Flight Pings")
        if ping_role is None:
            raise RuntimeError('Create a Discord role named exactly "Flight Pings" so the bot can announce scheduled events.')
        await channel.send(
            f"{ping_role.mention} Flight event: {event.url}",
            allowed_mentions=discord.AllowedMentions(roles=[ping_role]),
        )
        notice_saved = await execute(
            supabase.table("flights")
            .update({"discord_event_notice_sent": True})
            .eq("id", flight_id)
            .select("id")
        )
        if not notice_saved:
            raise RuntimeError("The flight was removed before its event announcement could be recorded.")
    return message


async def drain_flight_queue():
    async with flight_sync_lock:
        stale_before = datetime.utcnow().replace(microsecond=0).isoformat() + "+00:00"
        await execute(
            supabase.table("flight_sync_queue")
            .update({"status": "pending", "processing_at": None})
            .eq("status", "processing")
            .lt("processing_at", stale_before)
        )
        jobs = await execute(
            supabase.table("flight_sync_queue")
            .select("id,flight_id,attempts")
            .eq("status", "pending")
            .order("id")
            .limit(25)
        )
        for job in jobs or []:
            claimed = await execute(
                supabase.table("flight_sync_queue")
                .update({"status": "processing", "processing_at": datetime.utcnow().isoformat(), "attempts": job["attempts"] + 1})
                .eq("id", job["id"])
                .eq("status", "pending")
                .select("id")
            )
            if not claimed:
                continue
            try:
                await sync_flight_message(job["flight_id"])
                await execute(
                    supabase.table("flight_sync_queue")
                    .update({"status": "done", "processing_at": None, "processed_at": datetime.utcnow().isoformat(), "error_message": None})
                    .eq("id", job["id"])
                )
            except Exception as error:
                final = int(job["attempts"]) + 1 >= 5
                log.exception("Flight sync job %s failed", job["id"])
                await execute(
                    supabase.table("flight_sync_queue")
                    .update({"status": "failed" if final else "pending", "processing_at": None, "error_message": str(error)[:1000]})
                    .eq("id", job["id"])
                )


async def drain_flight_event_cleanup_queue():
    async with flight_event_cleanup_lock:
        stale_before = datetime.utcnow().replace(microsecond=0).isoformat() + "+00:00"
        await execute(
            supabase.table("flight_event_cleanup_queue")
            .update({"status": "pending", "processing_at": None})
            .eq("status", "processing")
            .lt("processing_at", stale_before)
        )
        jobs = await execute(
            supabase.table("flight_event_cleanup_queue")
            .select("id,discord_event_id,attempts")
            .eq("status", "pending")
            .order("id")
            .limit(25)
        )
        for job in jobs or []:
            claimed = await execute(
                supabase.table("flight_event_cleanup_queue")
                .update(
                    {
                        "status": "processing",
                        "processing_at": datetime.utcnow().isoformat(),
                        "attempts": job["attempts"] + 1,
                    }
                )
                .eq("id", job["id"])
                .eq("status", "pending")
                .select("id")
            )
            if not claimed:
                continue
            try:
                event_id = job.get("discord_event_id")
                if not event_id:
                    raise ValueError("Flight-event cleanup job has no Discord event ID.")
                guild = bot.get_guild(guild_id)
                if guild is None:
                    guild = await bot.fetch_guild(guild_id)
                try:
                    event = await guild.fetch_scheduled_event(int(event_id))
                except discord.NotFound:
                    event = None
                if event is not None:
                    try:
                        await event.delete()
                    except discord.NotFound:
                        pass
                await execute(
                    supabase.table("flight_event_cleanup_queue")
                    .update(
                        {
                            "status": "done",
                            "processing_at": None,
                            "processed_at": datetime.utcnow().isoformat(),
                            "error_message": None,
                        }
                    )
                    .eq("id", job["id"])
                )
            except Exception as error:
                final = int(job["attempts"]) + 1 >= 5
                log.exception("Flight-event cleanup job %s failed", job["id"])
                await execute(
                    supabase.table("flight_event_cleanup_queue")
                    .update(
                        {
                            "status": "failed" if final else "pending",
                            "processing_at": None,
                            "error_message": str(error)[:1000],
                        }
                    )
                    .eq("id", job["id"])
                )


async def write_heartbeat():
    await execute(
        supabase.table("bot_heartbeats").upsert(
            {
                "bot_key": "primary",
                "heartbeat_at": datetime.now(timezone.utc).isoformat(),
                "discord_guild_id": str(guild_id),
                "discord_connected": bot.is_ready(),
                "poll_interval_seconds": poll_seconds,
            },
            on_conflict="bot_key",
        )
    )


@tasks.loop(seconds=poll_seconds)
async def poll_queues():
    for name, operation in (
        ("heartbeat", write_heartbeat),
        ("expired-ticket-role", lambda: rpc("bot_reconcile_expired_ticket_roles", {})),
        ("role", drain_role_queue),
        ("flight", drain_flight_queue),
        ("flight-event-cleanup", drain_flight_event_cleanup_queue),
    ):
        try:
            await operation()
        except Exception:
            log.exception("%s queue poll failed", name)


@tasks.loop(hours=1)
async def reconcile_expired_memberships():
    try:
        await rpc("bot_reconcile_expired_vip_roles", {})
    except Exception:
        log.exception("Expired membership reconciliation failed")


async def initialize_aircraft_license_sync():
    await write_heartbeat()
    state = await execute(
        supabase.table("bot_heartbeats")
        .select("aircraft_license_sync_completed")
        .eq("bot_key", "primary")
        .limit(1)
    )
    if not state:
        raise RuntimeError("Aircraft license sync state is missing from bot_heartbeats.")
    if state[0].get("aircraft_license_sync_completed"):
        return

    guild = bot.get_guild(guild_id) or await bot.fetch_guild(guild_id)
    role_ids, role_names, _, _, _ = await get_role_map()
    for role_key in AIRCRAFT_LICENSE_ROLE_KEYS:
        resolve_role(guild, role_key, role_ids, role_names)

    imported_members = 0
    async for member in guild.fetch_members(limit=None):
        try:
            await sync_member_aircraft_licenses_from_discord(member, role_ids, role_names)
            imported_members += 1
        except Exception as error:
            if "not linked to a portal account" in str(error).lower():
                continue
            raise

    updated = await execute(
        supabase.table("bot_heartbeats")
        .update({"aircraft_license_sync_completed": True})
        .eq("bot_key", "primary")
        .select("bot_key")
    )
    if not updated:
        raise RuntimeError("Could not save aircraft license sync completion state.")
    log.info("Imported aircraft-license Discord roles for %s linked members", imported_members)


@reconcile_expired_memberships.before_loop
async def before_reconcile_expired_memberships():
    await bot.wait_until_ready()


@poll_queues.before_loop
async def before_poll_queues():
    await bot.wait_until_ready()


@bot.event
async def on_ready():
    guild = discord.Object(id=guild_id)
    bot.tree.copy_global_to(guild=guild)
    await bot.tree.sync(guild=guild)
    try:
        async with aircraft_license_sync_lock:
            await initialize_aircraft_license_sync()
    except Exception:
        log.exception("Initial aircraft-license role import failed; license queue jobs will wait.")
    if not poll_queues.is_running():
        poll_queues.start()
    if not reconcile_expired_memberships.is_running():
        reconcile_expired_memberships.start()
    log.info("Connected as %s", bot.user)


@bot.event
async def on_member_update(before, after):
    if before.roles != after.roles:
        async with aircraft_license_sync_lock:
            await sync_member_from_discord(after)


@bot.tree.command(name="sync-licenses", description="Sync your aircraft license roles to your portal profile.")
@app_commands.guild_only()
async def sync_licenses(interaction: discord.Interaction):
    await interaction.response.defer(ephemeral=True)
    try:
        async with aircraft_license_sync_lock:
            await sync_member_aircraft_licenses_from_discord(interaction.user)
    except Exception as error:
        return await interaction.followup.send(
            f"Could not sync aircraft licenses: {clip(error)}", ephemeral=True
        )
    await interaction.followup.send(
        "Your Discord aircraft-license roles are synced to your portal profile.", ephemeral=True
    )


@bot.tree.command(name="balance", description="Show your British Airways wallet balance.")
async def balance(interaction: discord.Interaction):
    rows = await execute(
        supabase.table("users").select("wallet_balance").eq("discord_user_id", str(interaction.user.id)).limit(1)
    )
    if not rows:
        return await interaction.response.send_message("Link your Discord account by signing in on the website first.", ephemeral=True)
    amount = int(rows[0].get("wallet_balance") or 0)
    await interaction.response.send_message(f"Wallet balance: **£{amount:,}**", ephemeral=True)


async def claim_reward(interaction, action):
    result = await rpc("bot_claim_reward", {"discord_id": str(interaction.user.id), "reward_action": action})
    if not result.get("ok"):
        retry = datetime.fromisoformat(result["retry_at"].replace("Z", "+00:00")).timestamp()
        return await interaction.response.send_message(f"Already claimed. Try again <t:{int(retry)}:R>.", ephemeral=True)
    await interaction.response.send_message(f"You earned **£{int(result['reward']):,}**.", ephemeral=True)


@bot.tree.command(name="work", description="Work for a one-time wallet reward.")
async def work(interaction: discord.Interaction):
    await claim_reward(interaction, "work")


@bot.tree.command(name="daily", description="Claim your daily wallet reward.")
async def daily(interaction: discord.Interaction):
    await claim_reward(interaction, "daily")


@bot.tree.command(name="vip-claim", description="Claim a VIP Member Status wallet payout.")
async def vip_claim(interaction: discord.Interaction):
    await interaction.response.defer(ephemeral=True)
    result = await rpc("bot_claim_vip_reward", {"discord_id": str(interaction.user.id)})
    if not result.get("ok"):
        if result.get("retry_at"):
            retry = datetime.fromisoformat(result["retry_at"].replace("Z", "+00:00")).timestamp()
            return await interaction.followup.send(
                f"Your next VIP reward is available <t:{int(retry)}:R>.", ephemeral=True
            )
        return await interaction.followup.send(result.get("message", "VIP reward unavailable."), ephemeral=True)
    await interaction.followup.send(
        f"VIP reward claimed: **£{int(result['reward']):,}**. "
        f"Membership-cycle payouts: **£{int(result['total_earned']):,} / £{int(result['reward_cap']):,}**.",
        ephemeral=True,
    )


@bot.tree.command(name="store", description="View store prices and available tickets.")
async def store(interaction: discord.Interaction):
    await interaction.response.defer(ephemeral=True)
    data = await execute(
        supabase.table("system_settings")
        .select("setting_key,setting_value")
        .in_("setting_key", ["class_unlock_prices", "ticket_prices", "charter_tickets", "membership_tiers"])
    )
    settings = {row["setting_key"]: row["setting_value"] for row in data}
    user_rows = await execute(
        supabase.table("users").select("id").eq("discord_user_id", str(interaction.user.id)).limit(1)
    )
    membership_tier = None
    if user_rows:
        memberships = await execute(
            supabase.table("vip_memberships")
            .select("membership_tier")
            .eq("user_id", user_rows[0]["id"])
            .gt("expires_at", datetime.now(timezone.utc).isoformat())
            .order("expires_at", desc=True)
            .limit(1)
        )
        if memberships:
            membership_tier = memberships[0]["membership_tier"]
    products = build_store_products(settings, membership_tier)
    view = StoreView(interaction.user.id, products)
    await interaction.followup.send(embed=view.make_embed(), view=view, ephemeral=True)


@bot.tree.command(name="buy", description="Buy a class unlock, ticket, charter, or VIP membership.")
@app_commands.choices(
    item_kind=[
        app_commands.Choice(name="One-time class unlock", value="unlock"),
        app_commands.Choice(name="Class ticket", value="ticket"),
        app_commands.Choice(name="Private jet charter ticket", value="charter"),
        app_commands.Choice(name="Membership", value="membership"),
    ]
)
async def buy(
    interaction: discord.Interaction,
    item_kind: app_commands.Choice[str],
    item_name: str = "VIP Member Status",
):
    await rpc(
        "bot_purchase_store_item",
        {"discord_id": str(interaction.user.id), "item_name": item_name, "item_kind": item_kind.value},
    )
    await interaction.response.send_message(f"Purchase complete: **{item_name}**.", ephemeral=True)


@bot.tree.command(name="pay", description="Transfer wallet funds to another linked member.")
@app_commands.describe(member="Recipient", amount="Amount in pounds")
async def pay(interaction: discord.Interaction, member: discord.Member, amount: app_commands.Range[int, 1]):
    if member.bot:
        return await interaction.response.send_message("You cannot pay a bot account.", ephemeral=True)
    await rpc(
        "bot_transfer_wallet",
        {"from_discord_id": str(interaction.user.id), "to_discord_id": str(member.id), "amount": amount},
    )
    await interaction.response.send_message(f"Transferred **£{amount:,}** to {member.mention}.", ephemeral=True)


@bot.tree.command(name="flight-host", description="Create or update a mirrored flight-host embed.")
@app_commands.describe(
    flight_id="Flight ID (example: #0011)",
    route="Flight route code (example: CC-R004)",
    plane="Plane type or registration (example: A320)",
    escorts="Escort details",
    pilots="Pilots assigned",
    atc="ATC assigned",
    ground_ops="Ground operations team",
    cabin_crew="Cabin crew assigned",
    coast_guards="Coast guards assigned",
    airport_workers="Airport workers assigned",
    origin="Flight origin",
    destination="Flight destination",
    time="Departure time (24-hour HH:MM or 12-hour AM/PM)",
    date="Departure date (YYYY-MM-DD or DD/MM/YYYY)",
    economy_class="Offer Economy on this flight",
    premium_economy_class="Offer Premium Economy on this flight",
    business_class="Offer Business on this flight",
    first_class="Offer First Class on this flight",
    plane_arrival="Aircraft arrival / positioning time (HH:MM)",
)
async def flight_host(
    interaction: discord.Interaction,
    flight_id: str,
    route: str,
    plane: str,
    escorts: str,
    pilots: str,
    atc: str,
    ground_ops: str,
    cabin_crew: str,
    coast_guards: str,
    airport_workers: str,
    origin: str,
    destination: str,
    time: str,
    date: str,
    economy_class: bool,
    premium_economy_class: bool,
    business_class: bool,
    first_class: bool,
    plane_arrival: str = "",
):
    if not isinstance(interaction.user, discord.Member) or interaction.guild is None:
        return await interaction.response.send_message("This command can only be used by a server member.", ephemeral=True)
    role_ids, role_names = await get_access_role_map()
    flight_host_role = resolve_role(interaction.guild, "flight_host", role_ids, role_names)
    admin_role = resolve_role(interaction.guild, "full_admin", role_ids, role_names)
    if flight_host_role not in interaction.user.roles and admin_role not in interaction.user.roles:
        return await interaction.response.send_message("The Flight Host or FlyCoreX - Admin role is required.", ephemeral=True)
    if interaction.channel is None:
        return await interaction.response.send_message("This command can only be used in a server channel.", ephemeral=True)
    try:
        departure = parse_departure(date, time)
    except ValueError as error:
        return await interaction.response.send_message(str(error), ephemeral=True)
    await interaction.response.defer(ephemeral=True)
    raw_id = flight_id.strip()
    if raw_id.lower().startswith("flight "):
        raw_id = raw_id[7:].strip()
    flight_number = f"Flight {raw_id}"
    async with flight_sync_lock:
        existing = await execute(
            supabase.table("flights")
            .select("status,host_info,notes")
            .eq("legacy_flycorex_id", raw_id)
            .limit(1)
        )
        current = existing[0] if existing else {}
        payload = {
            "legacy_flycorex_id": raw_id,
            "flight_number": flight_number,
            "route_code": route,
            "aircraft_arrival_time": plane_arrival,
            "origin": origin,
            "destination": destination,
            "aircraft": plane,
            "escorts": escorts,
            "pilots": pilots,
            "atc": atc,
            "ground_ops": ground_ops,
            "cabin_crew": cabin_crew,
            "coast_guards": coast_guards,
            "airport_workers": airport_workers,
            "required_license": plane or "Unspecified",
            "departure_at": departure,
            "flight_date": date,
            "display_time": time,
            "status": current.get("status", "Scheduled"),
            "class_availability": {
                "Economy": economy_class,
                "Premium Economy": premium_economy_class,
                "Business": business_class,
                "First Class": first_class,
            },
            "host_info": current.get("host_info", ""),
            "notes": current.get("notes", ""),
            "discord_guild_id": str(interaction.guild.id),
            "discord_channel_id": str(interaction.channel.id),
        }
        rows = await execute(
            supabase.table("flights").upsert(payload, on_conflict="legacy_flycorex_id", default_to_null=False).select("id")
        )
        flight = rows[0]
        message = await sync_flight_message(flight["id"])
        await execute(
            supabase.table("flight_sync_queue")
            .update({"status": "done", "processing_at": None, "processed_at": datetime.utcnow().isoformat(), "error_message": None})
            .eq("flight_id", flight["id"])
            .eq("status", "pending")
        )
    await interaction.followup.send(f"Flight **{flight_number}** saved and mirrored: {message.jump_url}", ephemeral=True)


@bot.tree.error
async def on_app_command_error(interaction: discord.Interaction, error: app_commands.AppCommandError):
    log.exception("Application command failed", exc_info=error)
    original = getattr(error, "original", error)
    message = str(original)[:1800] or "The request failed. Please try again later."
    if interaction.response.is_done():
        await interaction.followup.send(message, ephemeral=True)
    else:
        await interaction.response.send_message(message, ephemeral=True)


if __name__ == "__main__":
    bot.run(os.environ["DISCORD_BOT_TOKEN"])
