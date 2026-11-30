# Motor Track: MVP plan

An internal Android app for tracking rent payments from the company's motorbikes. It reads M-Money SMS to mark payments, alerts the team when a driver is late or short, and reports on collections and bank deposits.

Status (4 Nov 2026): milestones 1 to 3 work on the real project. The app has an intro with permission pages, cash payments, vehicle detail and the M-Money Reader. The Reader is tested on the MoMo phone with real M-Money SMS: it imported a driver's 4 payments from 31 Oct to 3 Nov. Version 0.4.1 adds push alerts on every phone (including "Payment received"), the Message driver sheet and editable alert settings and messages (tested end to end on an emulator through the live push function). Version 0.5.0 adds the Deposits tab (what each member holds, record and remove deposits, history), MoMo numbers in Settings and the Motor Track app icon. Version 0.5.1 fixes cards turning red 2 hours before the deadline on phones set to Rwanda time. Version 0.6.0 adds Reports: Collections (collected vs expected, rate, missed and late days, owed now, per-day chart, calendar, per-vehicle table) and Deposits (deposited, fees, not deposited, held per member, running chart, history), for today, this week, this month, any month or a custom range, with a vehicle filter (deleted vehicles left out, switched-off ones kept). Version 0.6.1: deleted vehicles leave reports and held money, switched-off ones stay in reports, and changing the deadline re-judges today's late alert. 22 Nov (database only, no new app): importing SMS in Reader setup brings back the MoMo payments of a vehicle that was deleted by mistake and added again. Version 0.6.2: the Reader reads money sent from Airtel numbers, and a pattern made with Fix no longer only fits the sample's sender. Next: release on all 3 phones.

---

## 1. Decisions made so far

| Topic | Decision |
|---|---|
| Late payment | **Closest day first** (since 26 Nov 2026; before that, oldest debt first). A payment fills the day it is sent, or yesterday if sent before the Day missed time (the grace window, e.g. 03:00 next day). Extra money goes to the newest missed days, then to future days as credit. The team can pick another day for any payment. A day paid after its own date is still "late". |
| Partial payment | Payments in one period **add up** (3,000 + 3,000 = paid). Alert at the deadline (default 20:00) if the total is still short. Overpayment (money left over after all debt is cleared) alerts right away and becomes credit for future days. |
| Rest days | **Fixed weekdays only**, set per vehicle (e.g. every Sunday). Daily vehicles only. |
| "Day passed" alert | Default **07:00 next morning**. Changeable in Settings to 23:00, midnight, 07:00 or 08:00. |
| MoMo username | Entered **exactly as MTN shows it** (e.g. `Xxx MUGABO`). A vehicle can have **several usernames**. |
| Unknown senders | **Ignored and never uploaded.** The Reader phones are also personal phones, so other transactions stay private. |
| Manual payments | Allowed, tagged `cash` or `other`. They count the same as MoMo payments. |
| Undeposited money | Tracked **per member's wallet**: who holds how much, and who deposited what. |
| Contract type | Ongoing rental with no target or end date. |
| Joining | **Name + shared team code, then an owner approves** (a returning phone since 0.9.0, "I'm new" since 0.10.0). No password, no account. Phones move to email sign-in later (§11.2). |
| Website | **Managers only**, at the `netlify.app` address for now. **Invite-only Google sign-in**: an owner creates the account for a Gmail address; no email codes. Signed out after **7 days without use**; owners can sign an account out remotely or switch it off. (§11.1) |
| Language | English screens. Messages to drivers are in **English and Kinyarwanda**. Built so Kinyarwanda screens can be added later. |
| Delete vehicle | Deleting is for a vehicle added by mistake: it **leaves the list, the reports and members' held money, with its payments**. To stop a vehicle but keep its history, use the Active switch (switched-off vehicles stay in reports). A vehicle deleted by mistake can be added again: importing its SMS in Reader setup moves its MoMo payments from the deleted vehicle to the new one (not payments removed by hand). |

---

## 2. Tech stack

| Layer | Choice | Why |
|---|---|---|
| Mobile app | **Flutter** (Dart), Material 3 | One codebase for Android now and iOS later. Good charts (`fl_chart`) and good Supabase support. |
| SMS reading | Small **native Kotlin** SMS receiver inside the Flutter Android project, plus a background job (`workmanager`) that scans the inbox every 15 min | A plain Kotlin receiver is the most reliable option on Android. The inbox scan catches anything the receiver missed (phone off, battery saver killed the app). |
| Shared backend | **Supabase, Free plan** (Postgres database, auto-generated API, realtime updates, Edge Functions, Cron) | Free with no card. SQL makes the reports and the debt calculation straightforward. Scheduled jobs (the 20:00 check) run free. |
| Push notifications | **Firebase Cloud Messaging** (Firebase Spark plan, free), used for push only | The standard way to push to Android. Spark stays free and never needs a card as long as we don't use Cloud Functions. |
| Who-are-you | Supabase **anonymous sign-in** + team code | Each phone gets an invisible identity. The database only answers phones that entered the team code. |
| App distribution | Signed **APK** via Firebase App Distribution (free) or shared directly | The Play Store won't accept SMS-reading apps unless they're the default SMS app. Sideloading is normal for internal tools. |
| Source code | Git + a private GitHub repo (free) | Backup, history, and later free APK builds with GitHub Actions. |

**Why not Firebase for everything?** Firestore is free, but the 20:00 and next-morning checks need scheduled functions. On Firebase those require the Blaze plan, which needs a card on file. Supabase runs scheduled jobs on the free plan.

**Free-plan limits that matter.** Supabase Free gives 500 MB of database. Three bikes produce well under 1 MB a year, so that's room for hundreds of bikes. **A free project pauses after 7 days with no activity.** Daily use prevents that, and a paused project can be restored from the dashboard with no data lost.

### Platform limits
- **iPhones can't be Readers.** iOS doesn't let apps read SMS. An iPhone can do everything else. iOS push later needs an Apple Developer account ($99/yr).
- **No Play Store** while the app reads SMS (see above).

---

## 3. How it fits together

```mermaid
flowchart LR
  subgraph R["Reader phone (Android)"]
    SMS[M-Money SMS] --> RX[SMS receiver<br/>+ 15-min inbox scan]
    RX --> P[Parse with saved template<br/>match MoMo usernames]
    P -->|matched only| Q[Upload queue<br/>retries when offline]
  end
  Q -->|HTTPS| DB[(Supabase<br/>Postgres)]
  DB --> AL[Recompute dues<br/>closest day first]
  CRON[Cron: every 5 min] --> DB
  DB -->|on alert| EF[Edge Function: push]
  EF --> FCM[Firebase Cloud Messaging]
  FCM --> ALL[Every member's phone]
  ALL <-->|read / write + live updates| DB
```

- **All business logic runs in the database** (dues, debt allocation, alerts), so every phone sees the same numbers and nothing depends on one phone being on.
- **Reader phones only send payments they matched.** Raw personal SMS never leave the phone.
- Every MoMo payment has a unique **FT Id**, so the same SMS read twice, or by two phones, is stored once.

---

## 4. Business rules

All dates and times use **Africa/Kigali** (UTC+2, no daylight saving).

### 4.1 Dues
A *due* is one amount a vehicle owes for one period.

| Frequency | Period | Due date | Rest days |
|---|---|---|---|
| Daily | One day | That day | Rest weekdays get no due |
| Weekly | 7 days | User picks the first due date, then every 7 days | n/a |
| Monthly | One month | User picks the first due date, then the same date each month (31st becomes the last day of shorter months) | n/a |

- Dues are only created while the vehicle is **active** and on or after its **start date**.
- **Deactivating** stops new dues. Today's due is removed if nothing has been paid toward it.
- **Changing the amount** applies from today's due onward. Past dues don't change.

### 4.2 Paying off dues (closest day first)
For each vehicle, payments are applied in time order. Each payment fills unpaid days in this order, until it is used up:

1. **The day the team picked** for it, if any (vehicle page → payment → *Count for a day…*, or *Count for arrears…* → a day). Or, with *Count for arrears…* → *All arrears, oldest first*: every day that was already arrears when the payment was sent, oldest first. The rest of the money goes on through the steps below (today, then credit).
2. **Yesterday**, if the payment was sent before yesterday's **Day missed time** (Settings, e.g. 03:00 or 07:00 next day). This is the grace window: yesterday counts as paid late, not missed.
3. **The day it was sent.**
4. **Older unpaid days, newest first.**
5. **Future days, soonest first**, as credit (rest days are skipped, since nothing is due on them). Credit pays future dues automatically when they're created.

**On time, late, partial and missed** (0.9.1, from the Settings, everywhere: statuses, cards, the calendar, alerts and reports):

- **On time:** paid in full by the **payment deadline** (Settings; a payment exactly at the deadline is on time).
- **Late:** paid in full after the deadline, but before **Day missed at** (Settings).
- **Partial:** not paid in full by Day missed at, but some money reached it by then. It counts against the on-time rate, not as missed, and stays partial if it is completed later.
- **Missed:** nothing reached it by Day missed at. If it is paid in full later it stays missed, and the day records when its arrears were cleared.
- Until Day missed at, an unpaid day shows as still open. Day missed at itself already counts as missed: a payment at exactly that moment gets no grace window, and the alert can fire then. The "not paid by the deadline" alert fires only after the deadline, so a payment exactly at the deadline is never called late. On the Home card, an unpaid yesterday shows in amber as "due by 14:00 (late)" until its Day missed time, and in red from then on.

The deadline and Day missed at are **team-wide**. There are no per-bike settings; if they are added later, only owners should be able to set them.

This is recalculated from scratch whenever a payment is added, edited, deleted or given a day, a due is created, or the Day missed time changes. With this little data, that takes milliseconds and keeps things correct.

| # | Sent | Amount | Situation | Result |
|---|---|---|---|---|
| 1 | 20:00 | 6k | Nothing owed | Today paid |
| 2 | 03:00 | 6k | Yesterday unpaid | Yesterday paid late; today pending |
| 3 | 03:00 | 6k | Yesterday already paid | Today paid early |
| 4 | 03:00 | 12k | Yesterday unpaid | Yesterday paid late, today paid |
| 5 | 03:00 | 6k | Yesterday unpaid, older arrears | Yesterday paid late; arrears unchanged |
| 6 | 03:00 | 18k | Yesterday unpaid, 6k arrears | Yesterday, today and arrears all cleared |
| 7 | 20:00 | 6k | Yesterday unpaid (now arrears) | Today paid; arrears stays at 6k and is flagged |
| 8 | 20:00 | 12k | Today unpaid, 6k arrears | Today paid, arrears cleared |
| 9 | 20:00 | 6k | Today paid, no arrears | 6k credit for tomorrow |
| 10 | 20:00 | 3k | Today unpaid | Today partly paid; the other 3k becomes arrears at the Day missed time |
| 11 | 03:00 | 6k | Yesterday unpaid, team picks "today" | Today paid; yesterday becomes arrears at the Day missed time |
| 12 | 15:00 | 6k | Yesterday unpaid, grace over | Today paid; yesterday stays in arrears |

| 13 | 03:00 | 3k | Yesterday unpaid | Yesterday partly paid (3k); not a missed day; the other 3k becomes arrears at 14:00 |
| 14 | 14:00:00 | 6k | Yesterday unpaid | Today paid; yesterday is arrears from 14:00:00 and counts as missed |
| 15 | 20:00 | 12k | Today unpaid, arrears on D-3 and D-5 | Today paid, then D-3 (newest first); D-5 next |
| 16 | 20:00 | 12k | Today unpaid, 6k arrears | Today and the arrears paid; no credit |
| 17 | 20:00 | 42k | Today paid, nothing owed | 42k credit, which pays the next 7 days on time |
| 18 | 20:00 | 12k, *Count for arrears* | Today unpaid, arrears on D-3 and D-5 | D-5 and D-3 cleared (oldest first); today still pending |

Rows 1–12 (with a 14:00 Day missed time) are tested in `supabase/tests/database/closest_day.test.sql`, rows 13–18 and *Count for arrears* in `arrears.test.sql`.

**Status of a due** (shown on cards, the calendar and in reports):

| Status | Meaning | Colour |
|---|---|---|
| Paid on time | Fully paid by the end of the due date | Green |
| Paid late | Fully paid, but after the due date | Amber |
| Partial | Some money received, still short | Amber outline |
| Unpaid | Nothing received | Red |
| Due / still open | Not yet paid, and its Day missed time hasn't come | Grey |
| Rest day | No payment expected | Light grey |

**Owner payment reports** (0.9.2). `day_ledger` keeps one row per bike and day (what it owed, what reached it, what reached it by Day missed at, when it was paid in full, became arrears at, arrears cleared at, the excuse and its type), rebuilt by `recompute_vehicle`. On time / late / partial / missed follow the rule above. `owner_report(from, to, week|month)` gives, per bike and period:
- days due, on time, paid late, partial and missed (on-time rate without excused, rest or still-open days);
- arrears added and paid off (days and amount), arrears at the period's end with the oldest day's age, and the average days to clear;
- collection rate, the on-time streak, and excused days (forgiven and postponed apart, with the forgiven amount).

`owner_arrears()` gives who owes, how much, how old and what was paid back. Both answer owners and members only.

**Report counts:**
- **Days missed** = due days that had **nothing paid toward them by their Day missed time**. Days paid ahead by credit, or the next morning inside the grace window, don't count. A rest day never counts.
- **Paid late** = dues that were fully paid only after their due date.
- **Owed now** = total overdue right now, across all dates.
- **Collection rate** = money received in the period ÷ money expected in the period.

**On the Home card**, today's status uses what was **sent today** (e.g. "Partial · 3,000 of 6,000"). Older debt is shown as its own line ("Also owes 6,000 from Mon 2 Nov").

**Excused days** (0.8.3, owner only). The owner can excuse one day or a range for a daily bike, past or future, with a reason (Sick, Bike repair, Accident, Family emergency, Other) and an optional note. An excused day owes nothing: it is never late, missed or arrears, sends no "not paid" alerts, and money already paid on it moves on to the next days owed by the rules above. Excusing a day in arrears clears it. Rest days and days before the start date are skipped. It can be undone (the day owes its amount again), and every excuse stays in a log with who, when and why. The card and calendar show "Excused · Sick". Weekly and monthly bikes can't be excused yet.

Each excused day is **forgiven** (the default: never charged) or **postponed**. Postponed is offered only for bikes with *On an ownership plan* switched on (owner only). It owes nothing on the day too, but is recorded as still owed at the end of the plan. Reports count forgiven and postponed days separately.

> **Ownership plans aren't built yet.** When they are, every postponed day pushes the plan's finish date back by one day: it is paid at the end instead of on the day. Until then, postponed days are only recorded and counted.

**Roles** (0.9.0). Members have a role: `owner`, `member` or `manager`. "I'm new" makes a **manager**; only an owner promotes. Excusing days, undoing an excuse, the ownership-plan switch, approving phones, roles, removing people and signing phones out are owner-only. The first owner is set once from the Supabase SQL editor.

- **Manager:** sees bikes, statuses, day colours, percentages and the "not paid by 20:00" / Day missed alerts, in day wording ("Owes 1 day (Mon)", "Owes part of Mon"); calls and messages drivers. Never an amount, and changes nothing. In the database, `is_member()` and `current_member_id()` answer only owners and members, so every rule on payments, deposits, dues, alerts, vehicles (the rent), members and the money views refuses managers. Managers read through `manager_bikes()`, `manager_calendar()`, `manager_payment_times()`, `manager_report()` and `manager_alerts()`, which return no amounts and answer only phones on the team. Notifications with amounts go to owners and members; managers get day-wording versions.
- **Re-linking a phone** ("I've joined before") creates a request that an owner approves; a phone claiming to be an owner needs another owner. Requests expire after 24 hours.
- **Owners** promote at once; demoting or removing an owner needs another owner's approval, and the last owner can't be demoted or removed. Signing out a phone is allowed alone. Everything is in `team_log`.

### 4.3 Matching an SMS to a vehicle
1. The SMS **sender** must be the one chosen in Reader setup (e.g. `M-Money`).
2. The text must fit the saved **template** (see 5.2). Other M-Money messages, like transfers you sent, are ignored.
3. The **name** is compared with every vehicle's MoMo usernames. Case, extra spaces and the masked phone are ignored.
4. If two vehicles share a username, the last 3 digits of the masked phone (`*********123`) decide. If it's still unclear, the payment is skipped and the Reader phone shows a warning.
5. No match means the SMS is **ignored** and never uploaded.
6. The payment time is the time **in the SMS** (`at 2026-11-02 19:57:24`), not the time the phone read it.

### 4.4 Alerts (sent to every member's phone)

| Alert | When | Example |
|---|---|---|
| Not paid by the deadline | Deadline (default 20:00) on the due date, if the period total is short | "RAD 123 A, Jean: 0 / 6,000 RWF received today" |
| Short by the deadline | Same check, some money received | "RAD 123 A, Jean: 3,000 / 6,000 RWF received today" |
| Day missed | Settings time (default 07:00 next day): one summary | "Yesterday 2 bikes didn't pay in full: RAD 123 A (0), RAE 456 B (3,000)" |
| Overpayment | When a payment leaves credit | "RAD 123 A, Jean sent 12,000. 6,000 kept as credit" |
| Payment received | Each new payment (MoMo: every phone; cash: every phone but the one that recorded it). Off switch in Settings. A payment that leaves credit gets the Overpayment one instead | "RAD 123 A · Jean sent 6,000 RWF. All paid up." |

A day only alerts if its due already existed before that day's deadline. So a bike registered at 21:00, or added with a past start date, never alerts for those days. Alerts resolve on their own once the day is paid. Each day alerts once per check, but changing the deadline (or the Day missed time) in Settings re-judges today: if the new time hasn't come yet, today's alert is cleared and fires again at the new time.

Every alert is also saved in the in-app **Alerts** list. Tapping one gives a **Message driver** button (see 4.6).

### 4.5 Deposits
- Each payment records **who holds the money**. For MoMo, that's the member whose phone read it. For cash, you pick.
- A deposit records: from whose wallet, amount deposited, fees (optional), date, bank reference/note.
- **Held by a member** = payments they received − (deposits + fees).
- **Not yet deposited (company)** = the total held by all members.

### 4.6 Messaging a driver
Never automatic. From an alert or a vehicle, **Message driver** opens a sheet with a suggested message in English and Kinyarwanda. You can edit it, then **Open in SMS app** opens your normal SMS app with the text filled in. You press send yourself.

Draft templates. **A native speaker needs to check the Kinyarwanda before release.** `{…}` fields are filled in automatically.

**Reminder** (nothing received):
> Hello {name}, a reminder that today's payment of {amount} RWF for motorcycle {plate} has not been received yet. Please send it today. Thank you.
>
> Muraho {name}, turabibutsa ko amafaranga y'uyu munsi angana na {amount} RWF ya moto {plate} ataratugeraho. Mwayohereza uyu munsi. Murakoze.

**Amount question** (short or different amount):
> Hello {name}, today we received {received} RWF for motorcycle {plate}, but the agreed amount is {expected} RWF. Could you tell us why the amount is different? Thank you.
>
> Muraho {name}, uyu munsi twakiriye {received} RWF ya moto {plate}, ariko amafaranga twumvikanye ni {expected} RWF. Mwatubwira impamvu amafaranga atandukanye? Murakoze.

**Missed day:**
> Hello {name}, we did not receive the payment of {amount} RWF for motorcycle {plate} for {date}. Please send it as soon as possible. Thank you.
>
> Muraho {name}, ntitwakiriye amafaranga {amount} RWF ya moto {plate} yo ku itariki {date}. Turabasaba kuyohereza vuba bishoboka. Murakoze.

The templates can be edited in Settings.

---

## 5. The Reader

### 5.1 Turning it on (Settings → Reader)
1. **Explain + permissions.** Asks for permission to read and receive SMS and to show notifications, then asks to exempt the app from battery optimisation. That last one matters on Tecno, Infinix, Itel and Samsung phones, which stop background apps.
2. **Pick the sender.** Lists the SMS senders on the phone with a message count and the latest preview. You tap `M-Money`.
3. **Pick a sample.** Shows recent messages from that sender. You tap a "You have received…" one.
4. **Confirm the fields.** The app highlights what it found, and you confirm each or tap *Fix* to select the right words:
   - Amount `6000` · Name `Xxx MUGABO` · Phone `*********123` · Date `2026-11-02 19:57:24` · Transaction `30012345678`
5. **Confirm the wallet.** "Money that arrives on this phone is held by: **{your name}** (MoMo 078…)". This links payments to the right person for deposits.
6. **Catch up.** "Found 14 payments from registered drivers in the last 30 days. Import them?" Repeats are skipped thanks to the FT Id, unless the stored copy belongs to a deleted vehicle: then it moves to the live vehicle the SMS matches.
7. **Done.** The Reader card in Settings shows "On · last checked 2 min ago".

### 5.2 Template
Steps 3–4 turn the sample into a saved pattern. The built-in one is `You have received {amount} RWF from {name} ({phone}) at {datetime}{skip}Balance:{skip} RWF. FT Id: {txid}.`: the `{skip}` after the date covers the "Message from sender: Sender:…,AcctId:…,FSP:Airtel." part that money from an Airtel number adds (since 0.6.2; Readers on the older MTN-only pattern switch automatically when the app opens). A pattern made with *Fix* works for other wordings too: it needs an amount, a name and a transaction ID (letters and digits, dots, dashes or slashes allowed) in the same order in every message. In the rest of the sample, numbers become `{num}` (any number) and repeats of a field become `{skip}`, so it fits other drivers' messages. A date is only read in the `YYYY-MM-DD HH:MM` form; otherwise leave it out and the time the phone got the SMS is used. One phone reads one SMS sender with one pattern. Templates are shared, so the second Reader can reuse the first one's. If MTN changes its wording, set up the template again. Nothing else changes.

### 5.3 Reliability
- **Two paths:** the instant receiver, and an inbox scan every 15 minutes and whenever the app opens.
- **Offline:** matched payments wait in a local queue and upload when the phone is back online.
- **Reader health:** every phone can see each Reader's "last checked" time. If a Reader hasn't checked in for 6 hours, the team gets a warning, so nobody assumes "no payment" when the real problem is "Reader phone is off".
- M-Money messages that look like "received" but don't fit the template are counted on the Reader phone ("2 messages couldn't be read"), so a wording change gets noticed.

---

## 6. Data model (Supabase / Postgres)

| Table | Key columns |
|---|---|
| `settings` (one row) | `team_code_hash`, `deadline_time` (20:00), `missed_alert_time` (07:00), `timezone` |
| `members` | `id`, `name`, `momo_number` |
| `devices` | `id` (anonymous auth uid), `member_id`, `fcm_token`, `platform`, `is_reader`, `template_id`, `last_checked_at` |
| `vehicles` | `id`, `driver_name`, `plate`, `phone`, `momo_usernames text[]`, `amount`, `frequency` (daily/weekly/monthly), `first_due_date`, `rest_weekdays int[]`, `start_date`, `is_active`, `deleted_at` |
| `dues` | `id`, `vehicle_id`, `period_start`, `period_end`, `due_date`, `amount_due`, `amount_paid`, `fully_paid_at` (unique per vehicle + period) |
| `payments` | `id`, `vehicle_id`, `amount`, `paid_at`, `source` (momo/cash/other), `sender_name`, `sender_phone_masked`, `tx_id` (unique), `held_by_member_id`, `recorded_by_member_id`, `note`, `deleted_at` |
| `allocations` | `payment_id`, `due_id`, `amount` (written by the recalculation) |
| `deposits` | `id`, `member_id`, `amount`, `fee`, `deposited_on`, `reference`, `note`, `recorded_by_member_id` |
| `alerts` | `id`, `type`, `vehicle_id`, `due_id`, `payment_id`, `body`, `created_at` (unique per type + due, so nothing alerts twice) |
| `sms_templates` | `id`, `sender`, `pattern`, `sample`, `created_by_member_id` |

**Database functions:** `join_team(code, name)`, `recompute_vehicle(id)`, `tick()` (every 5 min: create today's dues, run the deadline and missed-day checks, check Reader health), plus report queries for the date-range and vehicle filters.

**Security:** row-level security on every table, so only phones that joined with the team code can read or write. The app's public key is designed to be shipped inside apps. On its own it opens nothing.

---

## 7. Screens

| Screen | What's on it |
|---|---|
| **Join** (first launch) | Team code, your name (or "I'm returning" + pick your name) |
| **Home** | Today's total collected vs expected and how many bikes have paid · search (name, MoMo username, plate, phone) · filter chips (All / Not paid / Paid / Inactive) · vehicle cards · **+ Add vehicle** button bottom-right · bell icon for Alerts |
| **Vehicle card** | Plate + driver · status (Paid / 3,000 of 6,000 / Not paid yet / Rest day / Inactive) · amount + frequency · amount owed · last-7-days strip · Active switch · ⋯ menu (Edit, Record payment, Message driver, Delete) |
| **Vehicle detail** | Owed / credit · month calendar coloured by status · payment list (MoMo / cash tags) · actions |
| **Add / Edit vehicle** | Driver name · plate · phone · MoMo usernames (add several) · amount · Daily / Weekly / Monthly · first due date (weekly/monthly) · rest weekdays (daily) · start date · active |
| **Record payment** | Amount · date/time · cash / other · held by · note |
| **Alerts** | Grouped by day · each with **Message driver** |
| **Message driver** sheet | Template chips (Reminder / Amount question / Missed day) · editable bilingual text · **Open in SMS app** |
| **Reports: Collections** | Filters (Today / This week / This month / Pick month / Custom range; vehicles: all or some) · KPIs (Collected, Expected, Collection rate, Owed now, Days missed, Late) · collected-per-day chart vs expected · per-vehicle chart · payment calendar grid (bike × day) · per-vehicle table |
| **Reports: Deposits** | KPIs (Collected, Deposited, Fees, Not yet deposited) · held per member · collected vs deposited over time · deposit history |
| **Deposits** tab | **+ Record deposit**, recent deposits, what each member is holding |
| **Settings** | You · Reader · Alert times · Team (members, wallets, team code) · Message templates · About |

Clickable design of all of these screens: https://claude.ai/artifact/PEktzKYUAXMrMwohX21cHK (private until shared from its Share menu). Sample data: 3 bikes at 6,000 RWF/day for October 2026, and team members Aline, Kevin and Grace.

**Design system:** white cards on a light grey background, black for primary actions, Inter font with fixed-width digits. Status colours always come with a shape or label: green filled = on time, orange = late/partial, red outline = unpaid, grey = rest day. Blue is used only for "deposited" in charts.

---

## 8. Steps for you

Everything below is free and needs no card. **Don't upgrade Firebase to Blaze.**

### A. Supabase (database + backend)
1. Go to **supabase.com** → *Start your project* → sign in with GitHub (or email).
2. Create an organization on the **Free** plan → **New project**:
   - Name: `motor-track`
   - Database password: click *Generate*, then **save it in a password manager**. Don't paste it in chat.
   - Region: the closest one offered. Frankfurt (`eu-central-1`) is a good default for Rwanda.
3. **Authentication → Sign In / Providers →** turn on **Allow anonymous sign-ins** → Save.
4. **Project Settings → API keys:** copy the **Project URL** and the **publishable (anon) key** and send them to me. These two are meant to go into the app. **Never send the `service_role`/secret key or the database password.**
5. Later, when we set up the database, I'll ask you to run `supabase login` in the terminal. It opens your browser, so I never see a password.

### B. Firebase (push notifications only)
1. Go to **console.firebase.google.com** → *Create a project* → name `motor-track` → you can turn **Google Analytics off**. It stays on the free **Spark** plan.
2. **Add app → Android** → package name **`com.motortrack.app`** → *Register* → **download `google-services.json`** → skip the other steps. Keep the file. I'll tell you where it goes.
3. **Project settings → Cloud Messaging:** check that *Firebase Cloud Messaging API (V1)* shows **Enabled**.
4. **Project settings → Service accounts → Generate new private key** → it downloads a `.json` file. **This is a secret.** Don't send it in chat or commit it. Later you'll load it into Supabase with one command I'll give you.

### C. This computer
I can run these installs once you approve them, or you can do them yourself:
1. **Git:** git-scm.com
2. **Android Studio:** developer.android.com/studio (brings the Android SDK and Java)
3. **Flutter SDK (stable):** docs.flutter.dev/get-started/install/windows, then run `flutter doctor` and fix anything it flags
4. **Supabase CLI:** for running the database setup from here

### D. A test phone
1. On an Android phone: **Settings → About phone → tap *Build number* 7 times** → Developer options → turn on **USB debugging**.
2. Plug it in and accept the prompt. I'll install test builds on it.
3. For the real Reader test, a driver (or you, from a second SIM) sends a small MoMo amount from a registered username.

### E. Decide
- A **team code** (8+ characters). Share it only with the team.
- Who checks the **Kinyarwanda** templates.

---

## 9. Build order

| # | Milestone | Done when | Progress |
|---|---|---|---|
| 0 | Setup | Accounts ready, repo created, Flutter app runs on your phone, database tables created | **Done** |
| 1 | Join + vehicles | Join with team code. Add / edit / delete / activate vehicles. Search works. Data shows on every phone. | **Done** |
| 2 | Dues + payments | Daily/weekly/monthly dues with rest days. Manual payments. Debt allocation is correct (with tests; closest day first since 26 Nov). Today's total + card statuses. Vehicle detail. | **Done** |
| 3 | Reader | Setup wizard, receiver + inbox scan, offline queue, catch-up import. Tested with real M-Money SMS. | **Done** (0.3.1, tested on the MoMo phone) |
| 4 | Alerts | Push on all phones: deadline, missed day, overpayment, Reader health. Alerts list. Message-driver sheet. | **Done** (0.4.1). Still to do: a native speaker checks the Kinyarwanda, and a test notification on all 3 phones |
| 5 | Deposits | Record deposits, see per-member holdings and history | **Done** (0.5.0) |
| 6 | Reports | Collections + Deposits reports with date and vehicle filters | **Done** (0.6.0) |
| 7 | Release | Battery-saver testing on real phones, signed APK, installed on all 3 phones | |

**Tests:** the SMS parser (many sample messages, including `Xxx` names and odd spacing), the debt allocation (late, partial, overpaid, rest days, deactivated), and the report numbers.

---

## 10. Risks

| Risk | Mitigation |
|---|---|
| The phone's battery saver kills the Reader | Inbox scan every 15 min and on app open, battery-optimisation prompt, Reader-health warning |
| MTN changes its SMS wording | Template set up in the app, "couldn't read" counter |
| Supabase free project pauses after 7 idle days | Daily use keeps it awake; restore from the dashboard if it ever pauses |
| Someone extracts the key from the APK | Without the team code, the database refuses them (row-level security) |
| Two drivers with the same MoMo username | Last 3 phone digits decide; otherwise skip + warn |
| Kinyarwanda wording | Native speaker review; templates editable in Settings |

---

## 11. Website accounts, and moving phones to email sign-in

### 11.1 Website accounts (0.10.0)

The website is for **managers only** and holds people's personal data, so nobody can sign up for it.

- **Sign-ups.** Supabase Auth still allows sign-ups, because each phone signs in anonymously. A `before_user_created` hook (`public.hook_before_user_created`) lets **only anonymous users** through and refuses every other sign-up: Google, email, phone number. Tested on Supabase Auth v2.197: Google sign-in for an account that already exists **links** to it by the (case-insensitive) address and never reaches the hook; one that doesn't exist is refused.
- **Creating an account.** Only an owner, from the phone app (Settings → Manage team → Website accounts), through the `create-account` Edge Function. Inputs: a Gmail address, plus a manager already on the team or a new person's name (who joins as a manager). The function checks the caller's session with Supabase Auth, then the database checks that the caller is an owner's phone, the address is valid and has **no account of any kind yet**, the role is manager or member (never owner), the name is free and the owner has made fewer than 10 accounts in the last hour. Only then does it create the auth user (address confirmed, no password) through the admin API and link it to the team; if linking fails, the user is deleted again. It refuses calls from a browser (an `Origin` header). The service role key is only in the function's environment. Every step is in the team log.
- **What a website account sees.** Exactly what a manager's phone sees (the `manager_*` functions; no amounts, no tables with money). It counts only while it is **not switched off**, its person is still on the team with a manager or member role, and the request carries a **session that still exists and was used in the last 7 days**. `private.my_member_id()` / `my_role()` check this, so every rule follows. An hourly job deletes website sessions unused for 7 days, so the browser is signed out too.
- **Signing out and switching off.** An owner's **Sign out now** deletes the account's sessions: the very next request gets nothing, and it can sign in again. **Switch off** (`disable-account`) does the same and bans the auth user, so it can't sign in again. Removing the person from the team switches it off as well. **Turn back on** (`enable-account`) lifts the ban for the same person (not if they left the team). Adding a switched-off address again reuses its account and links it to whoever the owner picks; an address that belongs to anything else is still refused. Neither ever touches a phone, and the phone list and phone sign-out never touch website accounts.
- **Confirm email** must stay on in the live project: an anonymous phone can ask to add an email address to itself, and without confirmation it could claim a manager's Gmail before the owner adds it.
- Also fixed in 0.10.0: a phone could change its own `devices` row (and so point itself at another member, an owner included). And because row rules don't limit columns, an owner's or member's phone could, through the API, record a payment or deposit in someone else's name, change who recorded or holds one, turn cash into MoMo, edit amounts afterwards, or rename and re-date members. Now the app's database role may write **only the columns the app writes** (a list per table in `20261206000000_client_write_columns.sql`); the "who" columns are set by the database; tables the app never writes and the views take no direct writes; the publishable key alone writes nothing; nobody may TRUNCATE. New tables start closed: grant their columns explicitly.

- **Readers and roles.** The Reader's background job uses its own key, not the phone's session, so role changes never reached it. Now making someone a manager **pauses their phones' Readers** and notifies the owners. Paused, the heartbeat answers `reader_paused` (the phone keeps its setup) and uploads fail with an error, so payments stay queued on the phone. An owner's **Allow this phone's Reader** (`allow_reader`) lets it go on; the waiting payments then go up. Owner → member doesn't pause (members see the money). Removal signs the phone out, as before. Readers that already belonged to a manager when this went out were recorded as allowed, so the live Reader didn't stop.

Tests: `supabase/tests/database/client_writes.test.sql` `reader_pause.test.sql`, (every column a phone may and may not write; the hook callable only by Supabase Auth), `supabase/tests/database/web_accounts.test.sql` (the hook, owner-only checks, exactly the manager's data, 7 days, sign-out, switch-off, removal, "I'm new" approvals) and `supabase/tests/functions/web_accounts.test.mjs` (the same against the real local Auth server and Edge Functions).

**The website itself** (built on `feature/web`): `app/lib/main_web.dart`, managers only, the same screens as a manager's phone in a layout for phone browsers and computers. Google sign-in only; the access check reads the caller's own `devices` row (kind web, role manager), and when the database stops answering (Sign out now, 7 days without use, switched off) the site asks Supabase Auth whether the session still exists: ended → Sign in, still there → Ask an owner for access. Bundled Roboto, CanvasKit from the site, no service worker, no analytics. No database change was needed. Hosting: Netlify, deployed only by the GitHub job `deploy-web.yml` (main, after App tests, with the owner's approval in the production environment; the repository isn't linked inside Netlify). Headers in `app/web/_headers`: strict CSP (this site and our Supabase address only), HSTS, nosniff, no-referrer, Permissions-Policy, COOP, X-Frame-Options and noindex.

### 11.2 Plan: phones move to email sign-in (after the website is stable)

**Goal:** turn off sign-ups and anonymous sign-ins altogether, and retire the team code. Every person, on a phone or the website, then signs in with an account an owner approved.

**Why later:** it changes how every phone signs in, including the Reader phone. The website goes first and has to be stable before the phones move.

**Steps:**

1. **Decide how phones sign in.** Either Google (the same as the website; no email service needed; needs an Android OAuth client for `com.motortrack.app` with the release key's SHA-1, a deep-link redirect, and "Allow manual linking" on in Supabase Auth), or 6-digit email codes (needs our own email service, such as Resend, Brevo, Postmark or Amazon SES, on a domain with SPF, DKIM and DMARC, and the email template changed to show `{{ .Token }}`). Recommended: Google.
2. **Release A: "Add your account" on every phone.** In Settings, each phone links a Google account (or a confirmed email) to its **existing** anonymous user. The user id stays the same, so the Reader key, push token, held money and history stay attached. Manage team shows which phones are linked; owners follow up until every phone is.
3. **Test on the Reader phone first.** Its background job uses its reader key, not the session, so it should keep reading, but check it for a day before going further.
4. **Release B: new phones sign in instead of joining.** The Join screen becomes **Sign in**. The account must already exist: linked in step 2, or made by an owner (create-account, extended to phones). An unknown account is told to ask an owner. "I've joined before" and the team code go away.
5. **Server: close sign-ups.** In the dashboard, turn off **Allow new users to sign up** and **anonymous sign-ins**. Keep the hook as a second lock. Drop `join_team`, `team_members` and the team code in a migration.
6. **Clean up.** After telling the team, delete anonymous users that never linked an account.

**What to watch:** a phone that wasn't linked when sign-ups closed keeps working until it signs out or is reinstalled; after that it needs an owner-made account. Keep **Confirm email** on throughout. Decide the session length for phones (today they never expire).
