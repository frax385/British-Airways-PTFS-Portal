# British Airways PTFS portal

Static GitHub Pages portal, Supabase PostgreSQL/Auth backend, and a small Discord bot for a Roblox virtual airline community. The website only uses the Supabase **anon/public** key; the service-role key is only used inside the bot container.

## Project layout

- `index.html` — public scheduled-flight list and booking panel.
- `apply/index.html`, `profile/index.html`, `dashboard/index.html`, `store/index.html`, `menu/index.html`, `staff/index.html`, `owner/index.html` — clean folder-based routes.
- `assets/` — shared styles, Supabase client, configuration, and route modules.
- `supabase/schema.sql` — schema, RLS policies, triggers, RPCs, initial settings, and example ranks/roles.
- `bot/` — Python Discord bot, Supabase-backed flight/role/economy sync, migration utility, and CasaOS deployment files.

The in-flight menu is available from a boarding pass while its flight is marked `In Air`. Orders, cabin-specific service limits, and wallet charges are validated by Supabase; the Tier 1 flight manifest shows passenger orders to flight hosts. Menu item prices are editable in the Tier 4 `inflight_menu` setting, and Business item prices are capped at £100 each. The application page contains required role-specific questions and shared eligibility checkboxes; responses are saved as JSON through the `submit_application` RPC and are visible to HR in the review queue. Long-text answers require at least 301 non-whitespace characters, and the RPC independently validates that minimum, shared requirements, eligibility answers, activity rating, and role-specific game-minute minimums before saving. Designated disqualifying answers (including “No” to VC) are blocked in both the browser and the RPC.

## 1. Supabase setup

1. Create a Supabase project and run `supabase/schema.sql` once in **SQL Editor**.
   Existing projects should also run each new script in `supabase/migrations/` once. The wallet-adjustment feature requires `20261230_admin_adjust_wallet.sql`; post-flight rewards require `20261230_postflight_wallet_rewards.sql`; safe Discord role reconciliation requires `20261231_safe_discord_role_sync.sql`, followed by `20261231_employee_only_role_sync_and_audit_names.sql`, `20270101_tiered_memberships_and_refunds.sql`, `20270102_inflight_menu_ordering.sql`, `20270103_passenger_capacity_limit.sql`, `20270104_passenger_miles_and_badges.sql`, `20270105_rebalance_passenger_miles.sql`, `20270106_badge_only_shop_and_owner_preview.sql`, `20270107_fix_system_setting_save.sql`, `20270108_allow_unranked_employees.sql`, `20270109_aircraft_license_discord_sync.sql`, `20270110_fix_flight_crew_department_ambiguity.sql`, `20270111_round_robux_up.sql`, `20270112_per_member_staff_access.sql`, `20270113_owner_data_management.sql`, `20270114_discord_scheduled_events.sql`, `20270115_fix_owner_delete_challenge_ambiguity.sql`, and `20270116_discord_flight_ping_notice.sql`.
2. In **Authentication → Providers → Discord**, enable Discord and enter the Discord OAuth application client ID and secret. In the Discord Developer Portal, add the Supabase callback URL:

   `https://<SUPABASE_PROJECT_REF>.supabase.co/auth/v1/callback`

3. In Supabase **Authentication → URL Configuration**, set the site URL to your Pages origin and add the exact deployed URLs (including the trailing slash) to Additional Redirect URLs. For the clean `/apply/`, `/dashboard/`, etc. paths, publish as a GitHub user/organization site or attach a custom domain so the site is at the domain root.
4. Put the Supabase project URL and **anon/public** key in `assets/config.js`. Never put the `service_role` key in the website or commit it to the repository.
5. The bot polls `public.role_sync_queue`, `public.flight_sync_queue`, and `public.flight_event_cleanup_queue`; Realtime is optional.
6. Configure rank and role Discord IDs. Example (replace the IDs):

   ```sql
   update public.app_roles set discord_role_id = 'DISCORD_ROLE_ID' where role_key = 'pilot';
   update public.app_roles set discord_role_id = 'DISCORD_ROLE_ID' where role_key = 'full_admin';
   update public.ranks set discord_role_id = 'DISCORD_ROLE_ID' where rank_key = 'trial_pilot';
   ```

   Discord role IDs are optional and take precedence when set. Otherwise, the bot uses the configured exact name in `discord_role_names`, falling back to the app-role, rank, or aircraft-license display name. License mapping keys use `license:<dropdown label>`; if your Discord role name differs, configure that key in `discord_role_names`. The bot reconciles app roles marked `employee_role` or `membership_role`, employee ranks, and the nine aircraft-license roles; it never adds or removes staff-tier or unrelated community roles. Employees can have the employee role without a rank; the Tier 3 employee editor also allows clearing a rank. Removing all of a member's managed employee department and rank roles in Discord revokes their employee access on the next role sync, while preserving payroll and work history. Close any open shifts separately. `Flight Host` and `FlyCoreX - Admin` are read only for `/flight-host` permission checks. `Staff`, `Certified`, `Certified Pilot Trainer`, `Advertised Content Creator`, and other non-employee role mappings are removed by the employee-only migration and are not processed by the bot. Set channel IDs in `discord_channel_ids` as needed. The optional `airport_worker` role is intentionally excluded from Discord synchronization; `boarding_agent` remains managed and can be used for Airport Worker assignments.

   For an existing CasaOS bot, stop it before applying the role-sync and membership migrations. Apply the safe-role-sync migration first, then the employee-only migration, then the tiered-membership migration. Update/rebuild the bot from this repository before restarting it. The bot manages employee roles/ranks and configured membership roles; Flight Host and Full Admin roles are checked for permissions but never modified. Make sure matching Discord roles exist for Executive Club and VIP memberships; the bot can resolve them by their display names without IDs. The updated audit log shows account names instead of raw UUIDs. The bot skips pending jobs for other roles without changing those Discord roles.
7. Bootstrap the first Tier 4 administrator in SQL Editor after that person signs in once:

   ```sql
   insert into public.user_roles(user_id, role_id, source)
   select u.id, r.id, 'admin'
   from public.users u cross join public.app_roles r
   where u.discord_user_id = 'DISCORD_USER_ID' and r.role_key = 'full_admin'
   on conflict (user_id, role_id) do nothing;
   ```

   The role sync bot needs that person's Discord account linked in the portal before it can apply roles. Review and adjust the example ranks and rates in `public.ranks` for your organization.

### Recover portal roles removed by an older sync

The audit log records deleted `user_roles` rows. Before restarting the updated bot, inspect recent role deletions for the affected linked Discord account in SQL Editor:

```sql
select a.occurred_at, ar.role_key, ar.display_name, a.old_value->>'source' as previous_source
from public.audit_logs a
join public.users u on u.id = (a.old_value->>'user_id')::uuid
join public.app_roles ar on ar.id = (a.old_value->>'role_id')::uuid
where a.target_type = 'user_roles'
  and a.field_changed = 'DELETE'
  and a.actor_user_id is null
  and a.occurred_at >= now() - interval '24 hours'
  and u.discord_user_id = 'DISCORD_USER_ID'
order by a.occurred_at desc;
```

After confirming which rows should be restored, insert only intended `role_key` values into `public.user_roles` with source `admin`. Employee-role inserts queue Discord additions. Staff and community roles are no longer bot-managed: restore their portal records if needed and have a Discord admin reassign those Discord roles manually. Do not restore roles that were intentionally removed. Restore portal role rows before restarting the bot; do not use profile role sync while the old bot or stale role data is active.

For example, after checking the preview and editing the allowlist to contain only the roles you want back:

```sql
insert into public.user_roles(user_id, role_id, source)
select distinct u.id, ar.id, 'admin'
from public.audit_logs a
join public.users u on u.id = (a.old_value->>'user_id')::uuid
join public.app_roles ar on ar.id = (a.old_value->>'role_id')::uuid
where a.target_type = 'user_roles'
  and a.field_changed = 'DELETE'
  and a.actor_user_id is null
  and a.occurred_at >= now() - interval '24 hours'
  and u.discord_user_id = 'DISCORD_USER_ID'
  and ar.role_key = any(array['full_admin','employee_manager','hr','employee','staff','employee_portal_registered']::text[])
on conflict (user_id, role_id) do nothing;
```

## 2. GitHub Pages

1. Upload the project contents to the root of a GitHub repository. Enable **Settings → Pages → Deploy from a branch**, select the branch and `/ (root)`.
2. Set `assets/config.js` to the Supabase URL and public anon key, then publish. These values are intended to be public; Row Level Security is the protection boundary.
3. Verify OAuth on the actual deployed origin. The OAuth return URL is the page from which the user started Discord login.

### Local staff-panel preview

From the project root, run `python -m http.server 8765 --bind 127.0.0.1`, then open `http://127.0.0.1:8765/staff/?demo=1`. This localhost-only demo uses sample data and disables all actions; it does not bypass authentication or access control on the live panel.

## 3. Discord bot on CasaOS

1. Create a Discord application and bot. Enable the **Server Members Intent** in Bot → Privileged Gateway Intents. Add the bot with `bot` and `applications.commands` scopes. Grant **Manage Roles**, **Manage Events**, **Send Messages**, and **Embed Links**; ensure its highest role is above every role it manages. Create the exact `Flight Pings` role and make it mentionable. Do not grant Administrator.
2. Copy `bot/.env.example` to `bot/.env` and set the fresh bot token, application ID, server ID, flight-host channel ID, flight-event voice channel ID, Supabase URL, and Supabase **service-role** key. Keep `FLIGHT_TIMEZONE=Europe/Belgrade` for Central European time inputs (CET/CEST). Keep `.env` private and do not commit it.
3. Deploy `bot/docker-compose.yml` from the `bot` directory in CasaOS, or run:

   ```sh
   docker compose up -d --build
   docker compose logs -f ba-ptfs-bot
   ```

   Compose restarts the container unless stopped. The bot registers `/flight-host`, `/balance`, `/work`, `/daily`, `/vip-claim`, `/sync-licenses`, `/store`, `/buy`, and `/pay`. `/flight-host` requires `Flight Host` or `FlyCoreX - Admin`, keeps the free-text departmental roster workflow, accepts an optional plane-arrival time, upserts to Supabase, and creates or edits the mirrored embed. Website flight/status/booking changes are sent to Discord through `flight_sync_queue`. Scheduled voice events use the configured event voice-channel ID, start at boarding time (falling back to departure), default to two hours, and use the centered aircraft cover in `bot/assets/flight_event_cover.png`. New flight embeds include Discord-localized departure timestamps; the bot posts a separate `Flight Pings` role mention and event link below each new flight embed. Deleted flights enqueue their associated event for bot cleanup. After migration `20270109`, the bot imports existing aircraft-license roles into linked portal profiles once; `/sync-licenses` lets a member repeat that import later.
4. Employee Discord role changes are reconciled to `user_roles` and `users.rank_id`; aircraft-license role changes update `aircraft_licenses`, while portal grants/revocations sync through `role_sync_queue`. The bot does not manage `Flight Booked`, staff-tier, certified, creator, or other unrelated community roles. Economy pounds remain separate from payroll Robux.

### FlyCoreX SQLite migration

The supplied SQLite database currently has no flight, booking, or audit rows. To inspect any later copy and archive/import compatible records, put the ZIP or extracted database path into:

```sh
python bot/migrate_flycorex.py "path/to/sorce.zip" --dry-run
python bot/migrate_flycorex.py "path/to/sorce.zip"
```

The importer reads SQLite in read-only mode, is safe to rerun, stores source rows in `flycorex_migration_archive`, and only creates active portal flights/bookings when the source has the required portal fields and a linked Discord user. Incomplete or unlinked records are preserved in the archive for manual mapping.

**Credential safety:** the supplied archive includes a hard-coded Discord bot token. Revoke/reset it in the Discord Developer Portal and use only a newly generated token in `bot/.env`.

## Operations and important behavior

- A new account starts with £1,000. A new employee starts without an accepted employee role. Accepting one of the seven applications adds the corresponding employee role and queues Discord sync.
- Use Tier 4 settings to edit price/rate/cooldown/safety values. Changes to each setting require a reason and are recorded with old/new JSON values in the read-only audit log.
- Full Admin can grant or deduct whole-pound wallet funds from the Staff Panel. Every adjustment requires a reason, appears in the audit log, and cannot reduce a member below £0. This wallet is separate from Robux payroll.
- When a flight is marked Ended, the system queues one £5,000 wallet reward for each unique assigned crew member and booked passenger. A Flight Host or higher must approve the batch in the Flight Hosts tab; the approver cannot approve a batch containing their own reward. Canceled flights have pending rewards voided.
- The Full Admin settings tab reports the last bot heartbeat, role/flight sync queue backlogs, and the most recent sync failure. The audit log resolves actor and target accounts to Roblox usernames (falling back to Discord display names).
- Full Admin can set a maximum portal staff tier per member in the Staff Access tab. Higher tiers include lower-tier tools; assigning tier 0 removes portal staff access. These assignments are stored in Supabase and audited. The generic Discord `Staff` role alone does not grant Staff Panel access.
- The store has Frequent Flyer, Executive Club, and VIP Member Status memberships. Prices, duration, discounts, ticket expiry extensions, weekly-ticket cadence, and VIP payout settings are editable in the Tier 4 `membership_tiers` setting. Buying a higher tier charges its full price and replaces the current membership; downgrades and same-tier repurchases wait until expiry. Membership purchases and expiry changes are audited.
- Membership discounts are applied by the database when charging, with the matching discounted amount shown in the website and Discord store. Executive Club members may claim one Economy or Premium Economy ticket every seven days if they have that class unlocked. VIP payouts are £1,000 every four hours up to £300,000 during the membership cycle. The bot checks for expirations hourly and queues role removal.
- Host-canceled flights restore the full class ticket. A passenger may cancel before departure for 25% of the recorded ticket purchase price; unused class or charter tickets can also be returned for 25%. Host-canceled charter requests restore the full charter ticket, while passenger-canceled pending requests receive 25% of its purchase price.
- Wallet funds (`wallet_balance`, £) are independent from payroll (`robux_owed`, `total_robux_earned`). Each clock session calculates Robux from actual whole minutes and the custom user rate, then rank rate, then base rate; any fractional Robux is rounded up to the next whole Robux.
- The default class/ticket prices and ticket lifetimes are seeded in `system_settings`. Class tickets require their one-time class unlock. Charter tickets require `Private Jet Exclusive`. The website and `/store` Discord command offer the class tickets, unlocks, six charters (including Luxury A350 at £50,000 with a 14-day base expiry), and all three memberships. VIP costs £100,000, lasts 30 days, and lets holders claim £1,000 every four hours up to a £300,000 membership-cycle cap using `/vip-claim`.
- Flight Hosts can assign named employees to Pilots, ATC, Ground Operations, Cabin Crew, Escort Pilots, Coast Guard, and Airport Workers using phone-friendly checkboxes. A flight requires at least one pilot with the matching aircraft license; every other department is optional, and assignments can be edited later. Airport Workers can use the separate `airport_worker` role or existing `boarding_agent` employees. Flight schedules include route code, plane arrival, date/time, gate, boarding window, cabin availability, and public host information. The saved roster is mirrored into the website flight card and Discord embed.
- Employee Management assigns aircraft licenses from the fleet dropdown. Flight Hosts choose the same license values when scheduling a flight, so pilot eligibility matches those saved licenses. The scheduling license selection fills the corresponding full aircraft name; departure input uses Europe/Belgrade time (CET/CEST), while Discord timestamps render in each member's local time. Granting or revoking a license in the portal syncs its matching Discord role; changing one of those Discord roles updates the portal license record.
- Booking only offers the cabins configured for that flight, allocates a unique seat, consumes one valid class ticket, and saves the boarding code and seat to the passenger's profile. Booking does not add or remove a Discord role.
- Flight Hosts confirm boarded passengers from the live manifest. When the flight ends, each confirmed passenger receives the configurable default of 25 BA Miles once; milestone badges are granted automatically. BA Miles are separate from the £ wallet and Robux payroll. The BA Miles Shop sells profile badges only; Golden Wings currently costs 75 miles. Tier 4 can edit the miles-per-flight value, badge catalog, and badge shop offers. Awards, redemptions, and badge grants are written to the audit log.
- Flights are capped at 15 passengers to leave room within the 20-slot server for crew. Flight Hosts may choose a lower capacity, but the website and database reject capacities above 15.
- A passenger's boarding pass links to the cabin menu while the flight is In Air. Economy permits one meal service; Premium Economy permits two meal services with one complimentary snack required between them; Business permits repeat service with up to two drinks and two snacks per order; First Class items are included and allow repeat service. Staff can view each passenger's seat, cabin, boarding code, and order history in the flight manifest.
- The application has a seven-day default denial cooldown. HR can independently open/close each of the seven applications.
- Flight cancellation restores a used ticket and starts a fresh standard-ticket expiry window. Marking a flight `Ended` clocks out its open shifts and accrues payroll.
- BA Miles can only be redeemed for profile badges. Existing Miles Shop ticket offers are removed by migration `20270106_badge_only_shop_and_owner_preview.sql`; the purchase RPC and Tier 4 settings RPC also reject non-badge rewards.
- The signed-in account linked to Discord ID `962017050174324816` gets a dedicated Owner Preview tab at `/staff/`. Its member selector shows profile and Employee Hub data, including current roles, badges, passes, inventory, payroll, licenses, shifts, and available hosted/assigned flight manifests. Owner access is verified in Supabase against the authenticated user record; the preview has no write actions and does not grant general table access.
- The same designated owner account sees **Owner Tools** after applying the owner-data, scheduled-event, and owner-challenge migrations. It supports permanent per-record removal and batches of up to 50 records from one category, with one shared reason/password and per-record outcomes; it does not offer a whole-database wipe or delete Supabase Auth users, owner access, or its append-only deletion trail. Deleting a flight restores tickets for still-booked passengers and queues its Discord event for cleanup. Deleting a member profile does not delete the Auth login or remove Discord roles; those must be handled separately. Deploy `supabase/functions/owner-delete-record` and set `OWNER_CONFIRMATION_PASSWORD` as a Supabase Edge Function secret (Dashboard → Edge Functions → Secrets); never add the password to the repository or website configuration. The Edge Function fails closed until that secret is configured.
- Robux payouts are tracked as receipts; this portal does not perform Roblox purchases or real-money payments.

