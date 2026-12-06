# Motor Track

An internal Android app for a small motorbike rental business. Each driver pays a daily rent by MTN MoMo. Motor Track reads the M-Money SMS on the phone that receives the money, marks each driver as paid, alerts the team when someone is late or short, and reports on collections and bank deposits.

**Version 0.12.2** · Android · Flutter app + free Supabase backend + Firebase push notifications

<p>
  <img src="docs/screenshots/03-home.png" width="240" alt="Home screen: today's collection and vehicle cards">
  <img src="docs/screenshots/06-vehicle.png" width="240" alt="Vehicle page: amount owed and payment calendar">
  <img src="docs/screenshots/09-reports.png" width="240" alt="Reports: collected, collection rate, missed and late days">
</p>

> All screenshots use the made-up sample data from `supabase/seed.sql` (drivers, phone numbers and team members are not real).

## Contents

- [What it does](#what-it-does)
- [Using the app](#using-the-app)
  - [1. Install it](#1-install-it)
  - [2. First start and joining the team](#2-first-start-and-joining-the-team)
  - [3. Home: today at a glance](#3-home-today-at-a-glance)
  - [4. A vehicle's page](#4-a-vehicles-page)
  - [5. Recording a cash payment](#5-recording-a-cash-payment)
  - [6. Adding, changing or stopping a vehicle](#6-adding-changing-or-stopping-a-vehicle)
  - [7. Alerts and messaging a driver](#7-alerts-and-messaging-a-driver)
  - [8. Reports](#8-reports)
  - [9. Deposits](#9-deposits)
  - [10. Settings](#10-settings)
  - [11. Setting up the MoMo phone (the Reader)](#11-setting-up-the-momo-phone-the-reader)
  - [Everyday tips](#everyday-tips)
- [How it works](#how-it-works)
- [Project layout](#project-layout)
- [Running it on your computer](#running-it-on-your-computer)
- [Before you commit](#before-you-commit)
- [Tests](#tests)
- [Building the Android app](#building-the-android-app)
- [The website for managers](#the-website-for-managers)
- [The live backend](#the-live-backend)

More detail on the business rules, decisions and data model is in [docs/PLAN.md](docs/PLAN.md). The clickable design of every screen: https://claude.ai/artifact/PEktzKYUAXMrMwohX21cHK

---

## What it does

- **Payments record themselves.** The phone that receives MoMo reads each "You have received…" M-Money SMS, matches the sender to a driver and records the payment. Other SMS never leave the phone.
- **Today at a glance.** How much came in today, who paid, who is short, who hasn't paid yet, and what each driver still owes from earlier days.
- **Cash too.** Record cash payments by hand, and note who is holding the money.
- **Closest day first.** A payment fills the day it was sent, or yesterday if it came before the Day missed time the next morning. Extra money goes to the newest missed days, then becomes credit for the next days. The team can pick another day for any payment.
- **Alerts on every phone.** At the deadline (default 20:00) if a bike hasn't paid in full, the next morning if a day was missed, when a payment arrives, when someone overpays, and if the MoMo phone stops reading SMS.
- **Message a driver** with a ready-made reminder in Kinyarwanda and English. It opens your own SMS app; nothing is sent automatically.
- **Reports** for today, this week, this month, any month or any date range: collected vs expected, collection rate, missed and late days, charts, a payment calendar and a per-vehicle table.
- **Deposits.** Record bank deposits and see how much money each team member is still holding.
- **Shared and live.** Everyone on the team sees the same numbers, updated live. Joining needs only a team code and your name.

---

## Using the app

### 1. Install it

The app isn't on the Play Store (Google doesn't allow apps that read SMS unless they are the phone's SMS app), so it is installed from an APK file.

1. Get the latest APK from whoever builds it. Use the **arm64** file for almost every phone. Only very old 32-bit phones need the **arm32** one.
2. Open the file on the phone. If Android asks, allow your file manager or chat app to **install unknown apps**.
3. To update later, install the new APK over the old one. Your data stays, because it lives in the shared database, not on the phone.

### 2. First start and joining the team

<p>
  <img src="docs/screenshots/01-intro.png" width="220" alt="Intro page">
  <img src="docs/screenshots/02-join.png" width="220" alt="Join your team">
</p>

1. A few intro pages explain the app. Tap **Allow notifications** when asked, so alerts can reach you.
2. **Is this the MoMo phone?** Answer **Yes** only on the phone whose MoMo number drivers pay into. This takes you to [Reader setup](#11-setting-up-the-momo-phone-the-reader). Everyone else taps **No**.
3. **Join your team:**
   - First time: choose **I'm new**, type the **team code** and your name. An **owner has to approve** you (they get a notification); the phone waits until then, for up to a day. You join as a **manager** (see below) until an owner changes your role. (The very first person on a brand-new team, before there is any owner, joins straight away.)
   - Reinstalled or on a new phone: choose **I've joined before**, type the team code, tap **Find my name** and pick yourself. An **owner has to approve** the new phone (they get a notification); the phone waits until then, for up to a day. A new phone claiming to be an owner needs the *other* owner's approval. Your past payments and deposits stay linked to you.

There is no password or account. The team code is the key, so share it only with the team.

**Roles.** **Owners** can do everything, including approving phones, changing roles, removing people and signing phones out (Settings → **Manage team**). **Members** run the bikes and money as always, but can't excuse days, change roles or approve phones. **Managers** see Home, the bikes and their statuses, a driver's 5-week calendar (colours only), reports in percentages, and "not paid by 20:00" and Day missed alerts. They can **Call** and **Message** drivers. They never see an amount: cards say "Owes 1 day (Mon)" or "Owes part of Mon", payments show only their time, and messages and notifications use days ("RD 202 B didn't pay for Mon"). They have no Deposits page and change nothing; their Settings has only **Sign out** and the version. The database itself enforces all of this, not just the app.

**Website accounts** (0.10.0, for managers). The website itself comes in a later version; the accounts and their rules are ready. Nobody can sign up for the website: an owner adds a manager's **Gmail address** in Settings → **Manage team** → **Website accounts**, and that manager signs in with Google using the same address. Any other Google account is refused. A website account sees exactly what a manager's phone sees, never an amount. It is signed out after **7 days without use**, and an owner can **sign it out** at once from the phone, or **switch it off** (it can't sign in until an owner taps **Turn back on**, or adds the same address again, for the same person or someone else). Removing the person from the team switches it off too. Owners use the phone app only.

### 3. Home: today at a glance

<img src="docs/screenshots/03-home.png" width="260" align="right" alt="Home screen">

- **Collected today**: money received today against what is expected, with a bar showing how many bikes have paid, paid part, or not paid yet. Below it is today's deadline and whether the MoMo phone (the Reader) is working. The amount is every payment received today, whichever days it paid and whoever sent it (a former driver paying back old days too).
- **Tap Collected today** to see those payments. The top line is the same amount, split into money for today's days, for earlier days, and extra kept as credit. Each row shows the time, bike, driver ("former" if he no longer drives it), amount, MoMo or Cash, who holds it, the FT Id and what it paid, e.g. "Paid Tue 24 Nov (arrears)". A payment that came after midnight but before the Day missed time is listed on the day it came and marked "for" the day before. **‹ ›** go to earlier days. Tap a row to open it on the bike's page. If M-Money messages are waiting in Needs review, a line at the top says so (on the Reader phone, tap it to check them).
- **Bell** (top right): the [alerts](#7-alerts-and-messaging-a-driver). The red number is how many are new.
- **Search** by driver name, plate, MoMo name or phone number.
- **Filters**: All, Not paid, Paid, Inactive.
- **Vehicle cards**: the plate, the driver, the daily amount and rest days, and today's status:

  | Label | Meaning |
  |---|---|
  | Green **Paid · 6,000 at 07:42** | Paid in full today |
  | Orange **Partial · 3,000 of 6,000** | Some money came in, still short |
  | Grey **Not paid yet**, with "Due by 20:00" under it | Nothing yet, and the deadline hasn't come |
  | Red **Not paid yet**, with "Not paid by 20:00" under it | Nothing received and the deadline has passed (or older days are unpaid) |
  | **Rest day** | No payment expected today |
  | **Inactive** | The vehicle is switched off |

  A red line such as **Also owes 6,000 from Wed 4 Nov** shows older debt. If today's money all went to older days, the card says so. The row of squares is the **last 7 days** (green on time, orange late or partial, red missed, grey rest day). On time means paid in full by the payment deadline in Settings; late, after it but before the Day missed time; missed, nothing by the Day missed time.
- The **switch** turns a vehicle on or off. The **⋮** menu has Record cash payment, Message driver, Call, Edit and Delete. On the **Not paid** list, each card also has a **phone** button to call the driver straight away.
- **+ Add vehicle** at the bottom right.

<br clear="right">

### 4. A vehicle's page

<img src="docs/screenshots/06-vehicle.png" width="260" align="right" alt="Vehicle page">

Tap a card to open it. You see:

- The driver's phone, start date and **MoMo usernames** (the names the Reader looks for).
- **Owes** (or **Credit** if the driver paid ahead), and since when.
- **Record cash payment**, **Message driver** and **Call** buttons.
- A **calendar of the last 5 weeks**. Each day is coloured: green paid on time, orange paid late, red outline missed, grey rest day, outlined today. Tap a day to see what was paid for it.
- The **payment list** further down, with MoMo or cash tags. Each payment's **⋮** menu has **Count for a day…** (make it pay a chosen day first, for example when a driver says a 03:00 payment is for today, not yesterday), **Count for arrears…** (make it pay all days in arrears first, oldest first, or one arrears day you pick; the rest goes to today, then credit), **Place automatically** (undo either), and **Remove payment** for a mistake.
- The pencil (top right) edits the vehicle. The **⋮** next to it has **Excuse days…** for the owner (see below).
- **Excused days** (owner only): pick one day or a range, past or future, a reason (Sick, Bike repair, Accident, Family emergency, Other) and an optional note. Those days owe nothing: never late or missed, and no "not paid" alerts. Money already paid on them goes to the next days owed. The calendar and card show **Excused · Sick**. Tap an excused day to **Undo excuse**; the **Excused days** list below the calendar keeps who, when and why. For a bike **On an ownership plan** (a switch in the vehicle form, owner only), a day can be **Postponed** instead: still owed at the end of the plan. Reports count forgiven and postponed days apart.

<br clear="right">

### 5. Recording a cash payment

<img src="docs/screenshots/07-record-payment.png" width="260" align="right" alt="Record payment sheet">

From a card's **⋮** menu or the vehicle page, tap **Record cash payment**.

1. Type the **amount**, or tap a shortcut such as **6,000** or **All owed**.
2. **This payment covers** shows which days the money will clear: the day it is sent (or yesterday, before the Day missed time), then the latest unpaid days.
3. Choose **Cash** or **Other**.
4. **Who has the money?** Pick the team member holding it. This feeds the [Deposits](#9-deposits) tab.
5. Check the date and time, add a note if you like, and tap **Save payment**.

The other phones get a notification about it. MoMo payments are recorded automatically by the Reader, so you only use this for cash or money that didn't come through the MoMo phone.

<br clear="right">

### 6. Adding, changing or stopping a vehicle

<img src="docs/screenshots/08-add-vehicle.png" width="260" align="right" alt="Add vehicle form">

Tap **+ Add vehicle** on Home.

- **Driver name, phone number, license plate.** The phone number is used when you message the driver.
- **MoMo usernames.** Type each name **exactly as it appears in the M-Money SMS**, including `Xxx` if MTN hides part of it (for example `Xxx MUGABO`). Add more than one if the driver sometimes pays from another number. If a name is wrong, the Reader can't match that driver's payments.
- **Payment.** Daily, weekly or monthly, and the amount.
- **Rest days.** Fixed days each week with no payment (for example Sunday).
- **Start date.** Payments are expected from this day on.

To change a vehicle later, use **Edit** (in the **⋮** menu or the pencil on its page). A new amount applies from today; past days keep their old amount.

**Stopping a vehicle:** turn its **switch off**. No new days are expected, and its history stays in reports. Use **Delete** only for a vehicle added by mistake: it disappears from the list, the reports and the deposits, together with its payments.

**Drivers (0.11.0).** A bike and its driver are kept apart: what a driver owes stays with him, not with the bike.

- **Change driver** (owners, in the **⋮** menu on the bike's page): pick the new driver's first day. That day is his; the driver before stops the day before. Days with no driver owe nothing. To move a driver to another bike, use **Change driver** on the bike he moves to.
- **Already known?** When you add a driver, the app checks the phone number and MoMo names. If someone already has them, it offers that driver, so the same person isn't added twice.
- **Edit driver** (owners): name, phone and MoMo names. Every change is logged. Only owners can add a MoMo name, also from **Needs review**.
- **No driver from…** (owners): the bike has no driver after that day.
- **Drivers** (the badge icon on Home): everyone with a bike, then former drivers and what each owes. A driver's page has a section per bike he drove and his total.
- **A former driver pays what he owes:** record it from his page (**Record payment**). His MoMo payments always go to **Needs review** on the MoMo phone, where you pick him. Anything beyond what he owes shows as overpaid there; nothing moves by itself.
- **Count for an earlier bike…** (a payment's **⋮** menu): when a driver who moved bikes pays old days on his earlier bike, those days get the money first, oldest first.
- **Write off…** (owners, on a former driver's page): give up on chosen unpaid days. All are ticked to start with. It is logged, and **Undo** brings the days back.
- Managers see who drove each bike and former drivers as days owed ("owes 1 day"), never amounts.

The app before 0.11.0 can't change a driver any more: it shows "Update the app".

**Deleted one by mistake?** Add it again with the same MoMo username and a start date on or before its first payment. Then, on the MoMo phone, run **Settings → Set up Reader** again and leave **Import these payments** on. Its MoMo payments from the last 30 days move to the new vehicle. Cash payments have no SMS, so record those again by hand. Payments you had removed by hand stay removed.

<br clear="right">

### 7. Alerts and messaging a driver

<p>
  <img src="docs/screenshots/04-alerts.png" width="240" alt="Alerts list">
  <img src="docs/screenshots/05-message-driver.png" width="240" alt="Message driver sheet">
</p>

Alerts arrive as phone notifications on every team member's phone and are kept in the **Alerts** list (the bell on Home):

| Alert | When |
|---|---|
| **Not paid by 20:00** | At the deadline, if a bike has sent nothing for today |
| **Short by 20:00** | At the deadline, if a bike has sent part of today's amount |
| **Day missed** | At the Day missed time (e.g. 07:00 next day), one summary of the bikes that didn't pay in full. From then on that day is arrears |
| **Payment received** | Each new payment, with what the driver still owes |
| **Overpayment** | When a driver sends more than they owe; the extra becomes credit for the next days |
| **Reader offline** | If a MoMo phone hasn't checked its SMS for the time set in Settings (6 hours by default; daytime only). With two Readers, each phone alerts on its own |

An alert clears itself once the day is paid. If you move the deadline in Settings to a time that hasn't come yet, today's alert waits for the new time.

**Call** (next to Message driver on an alert, a card's menu and the vehicle page, and on each card of the Not paid list) opens the phone app with the driver's number filled in. Nothing is dialled until you tap call there. If a bike has no number, or only part of one, the app says so and offers **Edit**. Numbers are saved as +250 … (type them any way: 0788 123 456 works).

**Message driver** (on an alert, a card's menu, or the vehicle page) opens a ready-made message:

1. Pick **Reminder**, **Amount question** or **Missed day**.
2. Pick **Both** languages, **Kinyarwanda** or **English**.
3. Edit the text if you want, then tap **Open in SMS app**. Your normal SMS app opens with the text filled in. **Nothing is sent until you press send there.**

### 8. Reports

<p>
  <img src="docs/screenshots/09-reports.png" width="200" alt="Collections report">
  <img src="docs/screenshots/10-reports-charts.png" width="200" alt="Collected per day and by vehicle">
  <img src="docs/screenshots/11-reports-calendar.png" width="200" alt="Payment calendar and summary table">
</p>

The **Reports** tab has two parts, **Collections** and **Deposits**.

- **Period:** Today, This week, This month, **Pick month** (any past month), or **Custom range** (any dates).
- **Vehicles:** all, or tap one or more plates to see only those. Switched-off vehicles stay in reports, marked "(off)"; deleted ones are left out.

**Collections** shows:

| Number | Meaning |
|---|---|
| **Collected** | Money received in the period, against what was expected |
| **Collection rate** | Collected ÷ expected |
| **Days missed** | Due days with nothing paid toward them by their Day missed time (even if paid in full later) |
| **Paid late** | Days paid in full after the payment deadline, but before the Day missed time |
| **Partly paid** | Days with only part paid by the Day missed time (not counted as missed) |
| **Owed now** | Everything overdue right now, from any date |
| **Rest days** | Days with no payment expected |

Then a note about the bike with the most missed days, a **Collected per day** chart (per week or month for long periods), **By vehicle** bars (tap one to open the vehicle), a **Payment calendar** (one square per bike per day) and a **Summary** table.

Today's day only counts as missed or late once it is over, so a rate below 100% with 0 missed days usually just means today isn't paid yet.

<p>
  <img src="docs/screenshots/12-reports-deposits.png" width="200" alt="Deposits report">
  <img src="docs/screenshots/13-reports-deposits-chart.png" width="200" alt="Collected vs deposited chart">
</p>

**Deposits** shows what was collected, deposited to the bank, paid in fees and not yet deposited for the period, how much **each member holds right now**, a running chart of collected vs deposited, and the deposit history.

**Payment reports** (owners and members; the button at the top of Reports), for the last 8 weeks or 6 months:

- **Fleet:** collection rate, on-time rate and total arrears, week over week (▲ ▼ against the week before), with the arrears added and paid off.
- **Ranking:** drivers by on-time rate, with late, partial and missed days, the current on-time streak and excused days (forgiven and postponed counted apart). Excused, rest and still-open days don't count against the rate. Tap a driver for the coloured calendar of the period and the trend per week or month: on-time and collection rate, arrears added and paid off, how long arrears took to clear, and the arrears at each period's end.
- **Arrears:** who owes, how much, over how many days, how old the oldest day is, and what was paid back in the last 30 days.

These come from a per-day ledger the database keeps up to date with every payment, excuse and Settings change, and they use the same on time / late / partial / missed rule as the rest of the app. Managers see their own reports in percentages only, for this week, this month, the last 3 or 12 months, all time or chosen dates; the same choice works for a driver's calendar.

### 9. Deposits

<img src="docs/screenshots/14-deposits.png" width="260" align="right" alt="Deposits tab">

The **Deposits** tab shows how much rent is **not yet deposited**, split by team member: what each person collected, deposited and paid in fees.

To record a bank deposit, tap **+ Record deposit**, then:

1. Pick **whose money** it was (the member who held it).
2. Type the **amount deposited** (or tap **All … holds**), and any **fees**.
3. Set the **date**, and add the **bank reference** and a note if you like.
4. Tap **Save deposit**.

Tap a deposit in the history to see it in full or remove it if it was a mistake.

<br clear="right">

### 10. Settings

<p>
  <img src="docs/screenshots/15-settings.png" width="220" alt="Settings">
  <img src="docs/screenshots/16-settings-alerts.png" width="220" alt="Alert settings and messages">
</p>

- **Reader:** turn the MoMo phone's SMS reading on or off, or set it up.
- **Alerts:**
  - **Notifications on this phone** and **Test notification** (sends one to every phone, to check they all receive alerts).
  - **Payment deadline** (default 20:00) and **Day missed at** (default 07:00 next day; from 23:00 the same day to 14:00 the next). Until the Day missed time, money sent fills the previous day first; then that day counts as missed. These are shared by the whole team.
  - **Payment notifications**, **Overpayment alerts** and **Reader offline alert** switches.
- **Messages to drivers:** edit the three message templates. Words in `{curly brackets}` such as `{name}` and `{amount}` are filled in automatically.
- **Team:** the members and their MoMo numbers. Owners also get **Manage team**: approve or reject new phones, make someone owner, member or manager, remove someone (all their phones are signed out; their history stays), sign out any phone (for a lost or stolen phone), add, sign out, switch off or turn back on website accounts, and the log of all of it. Making someone a **manager pauses their phone's Reader** (the owners get a notification): MoMo payments wait on that phone until an owner taps **Allow this phone's Reader**. Removing someone signs their phones out, Reader included. Demoting or removing an owner needs the other owner's approval; the team always keeps at least one owner.

### 11. Setting up the MoMo phone (the Reader)

<img src="docs/screenshots/17-reader-setup.png" width="260" align="right" alt="Reader setup, step 1">

Do this once, on the phone whose MoMo number drivers pay into (Settings → **Set up Reader**):

1. **Permissions.** Allow **Read SMS**, and allow the app to ignore **battery saver**. Phones like Tecno, Infinix and Samsung otherwise stop the app in the background.
2. **Pick the sender:** tap `M-Money` in the list of SMS senders.
3. **Pick a sample:** tap a recent "You have received…" message. The app finds the amount, name, phone, date and transaction ID in it. It knows both of MTN's wordings: "from Name (phone) … FT Id" (also when money comes from an Airtel number, which adds "Message from sender: … FSP:Airtel" before the balance) and "from Name on your mobile money account … Financial Transaction Id". If something is wrong, tap **Fix** and show it the right words. The format you make is added to the ones the app knows, not swapped in. Numbers and names in the rest of the message are treated as changing, so the result fits every driver's messages, not just the sample's.
4. **Almost done:** confirm the MoMo wallet is yours, choose whether to **import past payments** from registered drivers, and tap **Turn on Reader**.

From then on, the Reader checks for new M-Money SMS straight away and also every 15 minutes, and uploads only payments from registered drivers. If the phone is offline, payments wait and upload later. The same SMS is never counted twice.

Also set **Android Settings → Apps → Motor Track → Battery → Unrestricted** on this phone.

<br clear="right">

### Everyday tips

- Keep the MoMo phone **on, charged and online**. If it stops checking, everyone gets a "Reader offline" alert. You can run two Readers (one per MoMo SIM): each has its own key, and the Home card shows each one, e.g. "Readers: Aline 2 min · Bob 7 h", with a phone in red once it has been quiet for the Reader offline time.
- If MTN changes the wording of its SMS, the payments it couldn't read wait under Settings → Reader → **Needs review** on the MoMo phone. Tap **Check and save**: the app fills in what it found, you pick the bike and check each field. Nothing is saved until you do. To read the new wording by itself from then on, run **Set up Reader** again and use **Fix** on one of those messages.
- Money from a name that is on no bike also lands in **Needs review** when it looks like rent: the amount is a whole number of a bike's rate (6,000, 12,000 …), or the surname matches a driver's MoMo name (MTN sometimes hides the first name as "XXX"). Save it with the box ticked and that name is read by itself from then on. If it isn't a driver, tap **Not a driver**: money from that name is skipped from then on (undo it at the bottom of the list). Other money from unknown names is skipped and only counted, under Settings → Reader. None of it leaves the phone.
- Typing in a MoMo payment by hand? Add its **FT Id**: then the Reader won't count its SMS again. Without it, a MoMo payment of the same amount for the same bike within 12 hours raises a **Maybe counted twice** alert: remove one of the two payments, or tap **Both are real**.
- Record every **bank deposit**, so "not yet deposited" stays right.
- Open the app regularly: the free backend pauses after **7 days with no use** (it can be restored from the Supabase dashboard with no data lost).

---

## How it works

```mermaid
flowchart LR
  subgraph R["MoMo phone (Reader)"]
    SMS[M-Money SMS] --> RX[SMS receiver<br/>+ 15-min inbox scan]
    RX --> P[Match template<br/>and MoMo usernames]
    P -->|registered drivers only| Q[Upload queue]
  end
  Q --> DB[(Supabase<br/>Postgres)]
  APP[Every team phone] <-->|read / write, live updates| DB
  CRON[Every 5 min:<br/>dues, deadline, missed day] --> DB
  DB -->|new alert| EF[Edge Function: push]
  EF --> FCM[Firebase Cloud Messaging] --> APP
```

- **The database does the bookkeeping.** Daily dues, closest-day-first allocation, statuses and alerts all run inside Postgres, so every phone shows the same numbers and nothing depends on one phone being on.
- **A scheduled job runs every 5 minutes** (`private.tick()`): it creates the day's dues, runs the deadline and day-missed checks and watches the Reader.
- **Alerts become push notifications** through a small Edge Function that sends them with Firebase Cloud Messaging.
- **Security:** row-level security on every table. A phone can read or write only after joining with the team code (it gets an invisible anonymous sign-in). Sign-ups other than these anonymous ones are refused by a Supabase Auth hook; website accounts exist only when an owner creates them (an Edge Function with the service role key, which never leaves the server). All times use Africa/Kigali.

---

## Project layout

```
motor-track/
├── app/                        Flutter app (Android now, iOS possible later)
│   ├── lib/
│   │   ├── main.dart           Start-up: connects to Supabase, picks intro / join / main screens
│   │   ├── config.dart         Backend URL and key, passed in at build time
│   │   ├── theme.dart          Colours and text styles from the design
│   │   ├── format.dart         Money, dates and Kigali time helpers
│   │   ├── prefs.dart          Small per-phone choices
│   │   ├── data/
│   │   │   ├── repo.dart       Everything the app reads from or writes to the database, with live updates
│   │   │   ├── models.dart     Vehicles, payments, members, deposits, alerts
│   │   │   ├── card_state.dart Today's status line on each vehicle card
│   │   │   ├── history.dart    Calendar days and their colours
│   │   │   ├── report.dart     Report periods and all report numbers
│   │   │   └── messages.dart   The three driver messages and their {fields}
│   │   ├── reader/             Dart side of the Reader: SMS template matching, setup, catch-up
│   │   ├── push/               Notification permission, token and tap handling
│   │   └── ui/                 One file per screen or sheet (home, vehicle detail, reports,
│   │                           deposits, settings, alerts, join, intro, Reader setup, …)
│   ├── test/                   Dart tests: card states, calendar, reports, messages, SMS template, catch-up
│   ├── android/app/src/main/kotlin/com/motortrack/motor_track/
│   │   ├── reader/             Native SMS receiver, 15-minute background scan, parser, upload queue
│   │   └── push/               Firebase messaging service and notification channels
│   ├── android/app/src/test/   Kotlin tests for the SMS parser
│   ├── env/example.json        Shape of the backend settings file (real ones are not in git)
│   └── pubspec.yaml            App version and packages
├── supabase/
│   ├── migrations/             The database, in order: tables, dues, allocation, alerts, push, security
│   ├── tests/database/         Business-rule tests (pgTAP): ledger, alerts, Reader, deadline changes
│   ├── functions/push/         Edge Function that sends notifications through Firebase
│   ├── seed.sql                Sample data for local development only
│   └── config.toml             Local Supabase settings
├── tools/make_icons.py         Draws the app icon for Android, iOS and web
├── docs/
│   ├── PLAN.md                 Business rules, decisions, data model, build order
│   └── screenshots/            The pictures in this README
└── dist/                       Built APKs to hand out (not in git)
```

---

## Running it on your computer

This runs the app against a **local** copy of the backend with sample data, so you can try things without touching the real data.

### What you need

- **Git**
- **Flutter 3.41.7** (stable), pinned in [.fvmrc](.fvmrc): https://docs.flutter.dev/get-started/install, or `fvm use` if you have [FVM](https://fvm.app). Other versions may rewrite `app/android` or `pubspec.lock` on build. Run `flutter doctor` and fix what it flags. The app needs Android 7 or newer (Flutter 3.41 requires it).
- **Android Studio**, for the Android SDK and an emulator (or an Android phone with USB debugging on)
- **Docker Desktop**, running (the local backend runs in Docker)
- **Node.js**, for `npx` (the Supabase CLI runs through it, nothing to install)

### Steps

1. **Get the code**

   ```bash
   git clone https://github.com/Yabsera-Haile/motor-track.git
   ```

   ```bash
   cd motor-track
   ```

2. **Start the local backend** (the first time downloads a few Docker images)

   ```bash
   npx supabase@3.0.0 start -x studio,imgproxy,storage-api,logflare,vector,mailpit,supavisor,postgres-meta,edge-runtime
   ```

   It prints an `API_URL` and a `PUBLISHABLE_KEY`. You need the key in step 4.

3. **Load the sample data**

   ```bash
   npx supabase@3.0.0 db reset
   ```

   This builds the database from `supabase/migrations/` and loads `supabase/seed.sql`: four bikes (one switched off) with payments from 1 Oct to 3 Nov 2026, deposits, and three members, Aline, Kevin and Grace. The local team code is `local-dev-code`.

4. **Tell the app where the backend is.** Copy `app/env/example.json` to the file for your device and fill in the local `PUBLISHABLE_KEY`:

   | File | Use it for | `SUPABASE_URL` |
   |---|---|---|
   | `app/env/emulator.json` | Android emulator | `http://10.0.2.2:54321` |
   | `app/env/local.json` | A phone on USB (after `adb reverse tcp:54321 tcp:54321`), or desktop/web | `http://127.0.0.1:54321` |

   These files are ignored by git.

5. **Run the app**

   ```bash
   cd app
   ```

   ```bash
   flutter run --dart-define-from-file=env/emulator.json
   ```

   (Use `env/local.json` for a USB phone.) In the app, go through the intro, choose **I've joined before**, enter `local-dev-code`, tap **Find my name** and pick **Aline**.

6. **When you're done**, stop the backend:

   ```bash
   npx supabase@3.0.0 stop
   ```

**Trying other times of day.** The database reads its clock from `app.now` when it is set, so you can test the 20:00 and next-morning checks in a database session, for example `set app.now = '2026-11-05 20:05+02'; select private.tick();`. The tests in `supabase/tests/database/` do this.

**Changing the database.** Add a new file in `supabase/migrations/` (never edit one that is already live), run `db reset` and the tests locally, then deploy it as described in [The live backend](#the-live-backend).

---

## Before you commit

This repository is public, so git hooks check every commit and push for the team's real names, phone numbers, plates and FT Ids (in files, comments, tests and commit messages). In each new clone, turn them on once:

```bash
git config core.hooksPath .githooks
```

Then build the local list they check against, once, and again whenever drivers or members change:

```bash
tools/make_real_names.sh
```

It reads the live database read-only and writes `.git/info/real-names`, which is never committed. More in [Keep out of git](#keep-out-of-git).

---

## Tests

Database rules (needs the local backend running):

```bash
npx supabase@3.0.0 test db
```

The website accounts end to end: the real local Auth server, the sign-up hook and the `create-account` / `disable-account` / `enable-account` Edge Functions (needs `supabase start` with edge-runtime, Node 22):

```bash
eval "$(npx supabase@3.0.0 status -o env)"; export API_URL PUBLISHABLE_KEY SECRET_KEY
node --test 'supabase/tests/functions/*.test.mjs'
```

GitHub runs both on every pull request that changes `supabase/` (and on pushes to `main`); see [.github/workflows/db-tests.yml](.github/workflows/db-tests.yml).

App logic:

```bash
cd app && flutter test
```

GitHub runs these and `flutter analyze` with the Flutter version in `.fvmrc` on every pull request that changes `app/`; see [.github/workflows/app-tests.yml](.github/workflows/app-tests.yml).

---

## Building the Android app

The app icon (Android, iOS, web) comes from `tools/make_icons.py`, which draws the Material Icons motorbike in white on the app's near-black. Run it from `app/` with the path to `materialicons-regular.otf` in the Flutter SDK (`bin/cache/artifacts/material_fonts/`) and a path for a preview image.

These files stay on the build PC and are not in git. Keep a backup of the first two: every update must be signed with the same key, or phones refuse to install it over the old version.

| File | What |
|---|---|
| `app/android/key.properties` | Signing key password |
| `app/android/app/upload-keystore.jks` | Signing key |
| `app/android/app/google-services.json` | Firebase config (download again from the Firebase console if lost) |
| `app/env/prod.json` | Supabase URL and publishable key of the live project |

Build releases only with the release script, from Git Bash at the repo root:

```bash
tools/release.sh            # a new release
tools/release.sh --rebuild  # the last release again, e.g. after a lost dist/ folder
```

Builds need JDK 17. Flutter uses Android Studio's bundled Java by default, and since it moved to Java 25 this Gradle fails with only the Java version as the error ("What went wrong: 25.0.4.1"). Point Flutter at a JDK 17 once per build PC: `flutter config --jdk-dir "<path to JDK 17>"`.

Before each release, raise `version:` in `pubspec.yaml` (both parts, e.g. `0.8.0+14` → `0.8.1+15`) and the version shown in Settings (`app/lib/version.dart`). Then commit, run the script, and commit the updated `tools/last-release-version-code` it leaves behind.

Hand out `dist/motor-track-<version>-arm64-v8a-release.apk` (most phones), or the `armeabi-v7a` one for older 32-bit phones. `dist/motor-track-<version>.sha256` has their checksums.

**Why a script.** A phone installs an update only if its *version code* is higher than the one it has. Since 0.8.0 the APKs are built with `--split-per-abi`, and Flutter then numbers them 1000 × ABI + build number: 0.8.0+14 is 1014 (armeabi-v7a) and 2014 (arm64-v8a). The same version built without `--split-per-abi` would be numbered only 15, and phones on 2014 would refuse it as a downgrade, which can't be undone without uninstalling (and so losing the Reader's setup). So the script:

- always builds with `--split-per-abi`;
- refuses to build if the arm64 version code isn't above the last release in `tools/last-release-version-code` (equal is allowed only with `--rebuild`), and records the new one afterwards;
- refuses to build from uncommitted code, with a Flutter version other than `.fvmrc`'s, or without the files above;
- checks every APK is signed with the team's key, has the expected version code and contains the app code, before copying it to `dist/`.

Before handing an APK out, check it contains the app code: `lib/arm64-v8a/libapp.so` (about 6.5 MB) must be inside the file. An APK without it installs fine but closes as soon as it opens. That happened once after the build folder moved: Flutter's cache in `app/.dart_tool/flutter_build` still thought the code was compiled. Deleting that folder and building again fixes it.

`app/build` is a junction to `%LOCALAPPDATA%\MotorTrackBuild\app-build`, so OneDrive doesn't lock build files mid-build.

---

## The website for managers

A manager can also use Motor Track in a browser, on a phone or a computer: Home, a driver's page with the calendar, Reports with the period picker, and her alerts, with Call (the number, a `tel:` link and **Copy**) and Message (the SMS app, or **Copy message**). It shows exactly what a manager's phone shows, never an amount. Sign-in is **Google only**, for addresses an owner added in **Manage team → Website accounts**. Any other account, or one that was switched off, sees **Ask an owner for access** and no data. After 7 days without use, or when an owner taps **Sign out now**, the site goes back to **Sign in** on its own. **Account → Sign out** signs this browser out.

What it is: `app/lib/main_web.dart` (the entry point), `app/lib/web/` (sign-in, the gate, the layout) and the shared manager screens (`app/lib/ui/manager_screens.dart`, `app/lib/data/manager_repo.dart`). It never contains the Reader or push code: `app/test/web_imports_test.dart` follows every import, and `tools/check_web_build.sh` checks the built JavaScript.

Build it (an `app/env/web.json` with exactly `SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY`, git-ignored like the other env files):

```bash
tools/build_web.sh
```

That runs `flutter build web -t lib/main_web.dart --no-web-resources-cdn --pwa-strategy=none` into `app/build/web`, then the checks: no Reader or push code, CanvasKit and fonts from the site itself (Roboto is bundled; nothing from Google Fonts or a CDN), no service worker, no analytics or tracking, no secret key. GitHub runs the same on every pull request that changes `app/`.

To try it on your computer: `cd app && flutter run -d chrome -t lib/main_web.dart --web-port 3000 --dart-define-from-file=env/local.json`. The local backend has no Google sign-in, so it stops at **Sign in**; the screens behind it are covered by `app/test/web_test.dart`.

### Hosting and deploying the website

The site is on **Netlify**, at its `netlify.app` address. The repository is **not linked inside Netlify**: the only way in is the GitHub Actions job [deploy-web.yml](.github/workflows/deploy-web.yml). It runs only for `main`, only after **App tests** passed for that commit, and only once an owner approves it in the GitHub **production** environment. It builds with the pinned Flutter version (`tools/build_web.sh`, checks included) and runs `netlify deploy --prod`. Every action in every workflow is pinned to a commit SHA.

The headers come from [app/web/_headers](app/web/_headers):
- a strict **Content-Security-Policy**: everything from the site itself, plus our Supabase address only. No inline scripts and no eval; `'wasm-unsafe-eval'` is there for CanvasKit;
- **HSTS**, **nosniff**, **Referrer-Policy: no-referrer**, a **Permissions-Policy** that turns off camera, microphone, location and the like, **COOP**, **X-Frame-Options: DENY** and **X-Robots-Tag: noindex**;
- **no-cache** on `index.html` and `flutter_bootstrap.js`, so a new deploy shows at once.

`tools/build_web.sh` writes the Supabase address into the CSP. To try a build with those headers on your computer: `python tools/serve_web.py`, then open http://127.0.0.1:8090/ (it leaves out HSTS and upgrade-insecure-requests over plain http). After a deploy, `tools/check_live_site.sh https://<site>.netlify.app <project-ref>.supabase.co` checks the live headers.

Set up once (by hand):

1. **Netlify site.** Sign in at app.netlify.com with Google. **Add new project → Deploy manually** and drop a folder holding any `index.html` (this makes the site without linking a repository). Then:
   - Rename it under **Project configuration → General → Project details** (the name becomes `https://<name>.netlify.app`).
   - Under **Build & deploy → Continuous deployment**, choose **Stop builds**, and set branch deploys and Deploy Previews to **None** where shown.
2. **Netlify token and site ID.**
   - **User settings → Applications → Personal access tokens → New access token**, with an expiry date. It can do anything on the Netlify account, so it goes only into the GitHub environment below.
   - The site ID is under **Project configuration → General → Project details → Project ID**.
3. **GitHub environment.** Repository **Settings → Environments → New environment** `production`:
   - **Required reviewers**: you.
   - **Deployment branches and tags**: selected branches, `main` only.
   - Environment **secrets**: `NETLIFY_AUTH_TOKEN`, `NETLIFY_SITE_ID`.
   - Environment **variables**: `SUPABASE_URL` (`https://<project-ref>.supabase.co`), `SUPABASE_PUBLISHABLE_KEY` (the publishable key, as in `app/env/prod.json`) and `SITE_URL` (`https://<name>.netlify.app/`).
4. **Google OAuth client.** In console.cloud.google.com (the Firebase project will do):
   - **Google Auth Platform → Branding**: app name Motor Track, a support email, and `supabase.co` under authorized domains.
   - **Audience**: External, **Publish app**. It only asks for the email address and name, which needs no review.
   - **Clients → Create client → Web application**, with the authorized redirect URI `https://<project-ref>.supabase.co/auth/v1/callback`. Copy the client ID and secret.
5. **Supabase.**
   - **Authentication → Sign In / Providers → Google**: on, with that client ID and secret.
   - **Authentication → URL Configuration**: **Site URL** `https://<name>.netlify.app`, and add `https://<name>.netlify.app/` to **Redirect URLs**, exactly.
6. **First deploy.** Push to `main` (or run **Deploy website** by hand from the Actions tab). Approve it under **Review deployments**, then run `tools/check_live_site.sh`.

## The live backend

The real data lives in a Supabase project on the free plan. Firebase (free Spark plan) is used only to deliver push notifications.

### First-time setup

1. `npx supabase@3.0.0 login` (opens the browser)
2. `npx supabase@3.0.0 link --project-ref <project-ref>`
3. `npx supabase@3.0.0 db push --remote` (CLI 3.0 targets the local stack unless you say `--remote`)
4. In the Supabase SQL editor, set the team code: `select private.set_team_code('your team code');`
5. Push notifications (done for the live project on 4 Nov 2026). CLI 3.0 asks before changing the live project; `--yes` confirms.
   - `npx supabase@3.0.0 functions deploy push --use-api --no-verify-jwt`
   - Function secrets, from a temporary `.env` file you delete straight after (on Windows the shell mangles JSON passed on the command line):
     `PUSH_SECRET=<long random string>` and `FCM_SERVICE_ACCOUNT='<the Firebase service-account JSON on one line>'`, then
     `npx supabase@3.0.0 secrets set --env-file <that file>`
   - In the SQL editor, store the function URL and the same secret in Vault:
     `select vault.create_secret('https://<project-ref>.supabase.co/functions/v1/push', 'push_function_url');`
     `select vault.create_secret('<same long random string>', 'push_secret');`
   - Check with Settings → Test notification in the app. It reaches every phone that has opened 0.4.0 or later.

   To change the push secret, repeat the last two steps with a new value. The old one stops working.

### Website accounts (0.10.0)

Once, in the Supabase dashboard, after `db push --remote` has created `public.hook_before_user_created`:

1. **Authentication → Sign In / Providers → Email**: turn on **Confirm email**.
2. **Authentication → Auth Hooks → Add hook → Before User Created**: type **Postgres**, schema `public`, function `hook_before_user_created`. Leave **Allow new users to sign up** and **anonymous sign-ins** on: the phones still need them, and the hook refuses everyone else.
3. Deploy the three owner functions (the service role key is already in every function's environment; nothing to set):
   `npx supabase@3.0.0 functions deploy create-account --use-api --no-verify-jwt`
   `npx supabase@3.0.0 functions deploy disable-account --use-api --no-verify-jwt`
   `npx supabase@3.0.0 functions deploy enable-account --use-api --no-verify-jwt`
   (`--no-verify-jwt`: they check the caller's session themselves; the gateway check doesn't accept the new signing keys.)

Google sign-in itself is set up with the website.

### Deploying a database change

Check what will change, then apply it:

```bash
npx supabase@3.0.0 db push --remote --dry-run
```

```bash
npx supabase@3.0.0 db push --remote
```

### Keep out of git

This repository is public. Never commit secrets (the Firebase service-account JSON, signing keys, `google-services.json`, `env/*.json` other than `example.json`, the database password or the secret key) or real data (driver names, phone numbers, SMS, balances or transaction IDs). The publishable key is designed to ship inside the app; on its own it opens nothing without the team code.

**The real-names check.** Git hooks in `.githooks/` look for the team's real names, MoMo names, phone numbers, plates and FT Ids before anything is committed or pushed: in every added line of every file (code, comments, tests, SQL, docs), in file names and in commit messages, and again for each commit on `git push`. To turn them on and build the list, see [Before you commit](#before-you-commit).

The list is real data, so it is kept in `.git/info/real-names` and never committed. A common first name that the made-up test data also uses can be let through on its own with an `allow` line there; the person's full name is still caught. Before opening a pull request, check its text too: `gh pr view --json title,body -q '.title + "\n" + .body' | python tools/check_real_names.py --text` (or pipe the text in before creating it). `python tools/check_real_names.py --tree` checks every file as it is now. Without access to the live data, create the list file empty; the hooks then pass.
