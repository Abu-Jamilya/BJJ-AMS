# NU Grappling AMS

A local athlete management system for the NU grappling club. It runs on this Mac with Ruby, WEBrick, and SQLite. The browser interface, styles, and scripts work offline.

## Start the app

Double-click **Start.command** in Finder. It uses a Homebrew Ruby if one is installed with the `webrick` and `sqlite3` gems, otherwise the Ruby built into macOS. Keep its Terminal window open and visit **http://127.0.0.1:4781** in your browser. Press **Control+C** in Terminal to stop the server. After installing a project update, stop the previous server and double-click **Start.command** again.

## Accounts, phones and tablets

There is one **administrator** (the head coach) and any number of **users** (other coaches, senior students).

| | Administrator | User |
|---|---|---|
| Log sessions, mark attendance, cancel sessions | ✓ | ✓ |
| Add and edit athletes, excused absences, competitions, brackets | ✓ | ✓ |
| Delete anything, award or undo promotions | ✓ | |
| Settings, promotion rules, terms, accounts | ✓ | |
| Student fund payments, Excel exports, backups | ✓ | |

The Mac that runs the app always counts as the administrator and never asks for a password.

1. Start the app normally and open **Settings → Accounts and phone access**. Create the administrator account: a username (for example `admin`) and a password of at least 8 characters that you don't use anywhere else.
2. Under **Users**, choose **Add user** for each person: their name, a username and a starting password. Give them these in person. They can change the password under **My account**.
3. Stop the server (**Control+C**) and double-click **Start for phones.command**. The Terminal window and Settings list the address to open on a phone, for example `http://192.168.1.5:4781`.
4. On the phone, open that address and sign in with the username and password. The phone stays signed in for 30 days, or until the server restarts.

How it is protected:

- Only devices on a private local network can connect. Requests from internet addresses are refused.
- After 5 wrong passwords, that device is locked out for 5 minutes.
- Accounts can be disabled or deleted at any time. **Sign everyone out** ends every session.
- Accounts are stored as salted password hashes in `access.json` next to the database, not inside it, so restoring a backup doesn't change them. Older versions' single coach password becomes the administrator account (username `admin`).

**Important:** the connection uses plain HTTP, so it isn't encrypted. Use it only on a Wi-Fi network you trust, not public or guest Wi-Fi. University Wi-Fi often blocks phones from reaching other devices. If that happens, a small router of your own, or the Mac's own hotspot, usually fixes it. When you don't need phones, start the app with the normal **Start.command**, which accepts connections from this Mac only.

**When the Mac is off, or the app isn't running, nobody can use the app**, because the app and its data live on this Mac. Phones can't reach it, and nothing is recorded until it's running again. To use it without the Mac, it would have to run on a server instead (see the project notes).

## Ruby version

macOS still ships Ruby 2.6 at `/usr/bin/ruby`, but Apple has deprecated it and may remove it in a future macOS. To be ready, install a current Ruby:

```bash
brew install ruby
```

```bash
$(brew --prefix ruby)/bin/gem install webrick sqlite3
```

After that, **Start.command** and **Restore.command** pick the newer Ruby automatically. To force a specific Ruby, set `NU_AMS_RUBY` to its path.

## Athletes and sessions

1. Open **Athletes → Add athlete**. Enter the first name and surname, current belt, stripes, and the date to start tracking this rank. NU ID (unique per athlete), the date they started training, club, group, date of birth, gender, weight in kilograms, height in centimeters, and coach notes are optional. Date of birth and gender are used for tournament divisions.
2. Open **Sessions → Log session**, or start from a template. A session has a training name (**NU Grappling** by default), club, date, start time, format, duration, **Led by**, attendance, optional topics, and **What we worked on**, a free-text box for anything you want to note. Use **Edit** on a saved session to correct it.
3. **Led by** is the coach or senior student who ran the training. Type a name or pick one from the suggestions (earlier leaders and athletes on the roster). **Reports** counts how many trainings each person led.
4. **Topics** are broad areas such as Takedowns, Guard passing, Arm submissions, Chokes, Leg locks or Sparring. Tick any that fit, or none. Add, rename or delete topics under **Topics**.
5. The athlete profile shows NU ID, age, how long they have trained, belt and stripes, attendance for the current term and month, and all visits. The administrator also sees a one-click **Paid / Not paid** student fund switch for the current term. Below that are topics trained, measurements, competitions, and rank history. To update or clear a measurement, choose **Edit**. Each change of weight or height is added, with its date, to **Measurement history**.
6. On an athlete profile, open **Tournament history → Add tournament** to record a result at any event.

## Attendance reports

**Reports** shows one month at a time (use **‹ ›** to change month):

- sessions held, total visits, average attendance, and athletes per session
- each athlete's main sessions attended out of main sessions held, as a percentage, plus an **Extra** column with the free sessions they attended
- **Led by:** how many sessions each coach or senior student led, and how many hours

**Year overview** shows every athlete's monthly attendance percentage (main sessions only) for the whole year, plus yearly totals per leader.

A session counts as held once its date has passed and at least one athlete is marked as attending. Planned sessions, and past sessions with no attendance marked, are left out. The Overview page shows the team's average attendance for the current month.

## Tournaments, divisions and brackets

Open a competition under **Competitions**.

1. **Edit entries** adds athletes from the roster.
2. **Add division** creates a category from any mix of format (Gi/No-Gi), gender, age range, belts and weight range, for example *No-Gi · Male · 18+ yrs · Blue/Purple · up to 76 kg*. Leave a limit empty for “any”. If you leave the name empty, the app builds it from the limits.
3. **Assign automatically** places each athlete without a division into the first division that fits them. Age is counted on the competition day. **Weigh-ins and divisions** lets you enter weigh-in weights (used instead of the profile weight) and move athletes by hand.
4. Open a division and choose **Draw bracket**. Athletes are placed in random order in a single-elimination bracket. When the number of athletes isn't a power of two, some first-round matches are byes: the athlete goes straight through.
5. From the competition day, pick the winner and method (submission, points, advantages, decision, DQ, walkover) for each match. Winners move on automatically. When the final is decided, results are filled in: Gold, Silver, Bronze for both semi-final losers, and Competed for everyone else. They appear on each athlete's profile.
6. A result can be cleared until the next match has a result. **Clear bracket** removes all matches so you can draw again. Athletes in a drawn bracket can't be moved to another division until the bracket is cleared.

## Excused absences and cancelled sessions

**Excused absences.** On an athlete's profile, choose **Excused absences → Add**. Pick the reason (Injury, Illness, Exams, Travel or Other), the dates and an optional note.

- Main sessions held during that period don't count against the athlete's attendance percentage, either in reports or in promotion rules.
- If they come anyway, the session counts as attended.
- The roster and profile show **Excused** while the period lasts, and reports have an **Excused** column.

**Cancelled sessions.** Open a session and choose **Cancel session** (with an optional reason). To cancel a whole period such as a holiday or exam week, use **Schedule → Cancel dates…**.

- Cancelled sessions stay in the schedule, crossed out.
- They never count as held, can't take attendance, and can be restored.
- Sessions that already have attendance can't be cancelled.
- Changes to a repeating training leave cancelled sessions cancelled.

## Terms and the student fund

**Student fund** (menu, administrator only) lists every active athlete by name with one switch each: **Not paid** or **✓ Paid**. Click to change it, and use the search box to find a name quickly. The count at the top shows how many have paid.

Payments are kept per term, so everyone starts as not paid in a new term. If no term covers today yet, the page shows the current one, **Fall** (1 August–31 December) or **Spring** (1 January–31 July), and creates it with the first click.

**Settings → Terms** holds each university term's name and first and last day. Change the dates there when the official schedule is known. **Reports** can also show attendance for a whole term: pick it under **Terms**.

## Alerts, exports and printing

- **Haven't trained recently** on the Overview lists active athletes with no visit for 14 days or more. Athletes who are currently excused are left out. Change the number of days in **Settings → Terms and alerts**.
- **Excel ↓** buttons (administrator) download real Excel files:
  - **Athletes:** the roster
  - **Reports:** attendance for the month or term, plus who led the sessions
  - **Sessions** and **Schedule:** sessions with attendees
  - **Competitions:** all results
  - **Student fund:** who has paid for a term
- **Print / PDF** on Reports opens the print dialog. Choose **Save as PDF** to get a clean, white, printable page.

## Correcting mistakes

- **Edit** is available on athletes, sessions, templates, topics, competitions, divisions, excused absences, terms, and tournament results.
- **Delete** is available on the same records and on individual measurements. A confirmation page lists everything that will be removed with the record (for example an athlete’s visits and results). To keep an athlete’s history, set their status to **Paused** instead.
- **Undo** on the most recent promotion returns the athlete to their previous rank.
- Before every deletion the app saves a separate backup labelled **Before deletion** in Settings.

## Schedule and repeating trainings

**Schedule** shows a month calendar. Use **‹ ›** to move between months and **Year view** to see all 12 months at once. On a phone the month appears as a list.

- **Plan a future session:** choose **Plan session**, or click a day number in the calendar. Set the date, an optional start time, who leads it, and optional topics. Leave attendance empty: it can only be marked on or after the session date. Planned sessions don't count toward promotions until athletes are marked as attending.
- **Repeating training:** choose **Repeating training**. Pick the days of the week (for example Tue and Thu), a start time, and either an end date or a **number of sessions** (for example 12), up to one year. The app creates a planned session for every matching day from today on. A template's **Repeat weekly** button starts one with the template's details.
- **Editing one session** of a repeating training (for example another leader because the coach can't come) changes that date only. The session stays part of the training and is tagged **Edited separately**.
- **Changing a repeating training** (its leader, time, days or dates) updates its upcoming sessions **in place**: they are not deleted and recreated. Sessions that already happened, have attendance, or were edited separately keep their own details. Sessions are added only for new dates, and removed only for dates the training no longer covers.
- **Deleting a repeating training** removes its upcoming sessions without attendance. Earlier sessions stay in the session log.
- Calendar colours: purple is planned, green has attendance recorded, and orange means the date has passed but attendance hasn't been marked yet.

## Session templates

**Templates** holds the club's regular trainings, all named **NU Grappling**:

| Template | Days | Time | Type |
|---|---|---|---|
| No-Gi training · evening | Tue, Thu | 18:00–20:00 | Main |
| Open mat | Sat | 18:00–20:00 | Main |
| No-Gi training · morning | Mon, Wed, Fri | 09:00–11:00 | Free to attend |
| No-Gi open session · Sunday | Sun | 18:00–20:00 | Free to attend |

**Main and free trainings.** Every session, template and repeating training has a **Free to attend** box. Main trainings count toward attendance percentages. Free ones still record who came, but they are shown separately as **extra** training and never raise or lower anyone's main percentage. Trainings held outside every term (holidays such as the winter break) or inside a university break are extra too, even if they are main trainings; they get an **Outside term** tag. Until a term is set up, every date counts as term time.

**Two attendance tracks.** Reports, the year overview, the Excel export and each profile show **Main attendance** (main trainings in term time) and **Overall** (every training held, main and extra). Free sessions have a green **Free** tag, and a dashed outline in the calendar. Promotions count every attended session, main or free.

**Repeat weekly** on a template creates a repeating training on its usual days, for the whole term at once. **Log session** starts a single session dated today: mark the athletes who actually attended, and save. Edit a template to change its days, times, leader or usual athletes, or choose **New template**.

## Belts and stripes

**Settings → Promotion rules → Edit promotion rules** decides when an athlete shows as **Ready for review**. The coach still confirms every promotion, chooses the award date (today or earlier), and records a reason when promoting before the rules are met.

The rules are built from **paths**:

- An athlete is ready when **any one path** is complete. Paths are joined with **OR**.
- A path is complete when **all** its conditions are met. Conditions are joined with **AND**.
- The next stripe and the next belt (after the 4th stripe) each have up to 3 paths of up to 4 conditions.

Conditions you can use, all counted since the last promotion (or the tracking start date):

| Condition | Meaning |
|---|---|
| Main-session attendance (%) | Main sessions attended ÷ main sessions held |
| Main sessions attended | Number of main sessions |
| Free sessions attended | Morning and Sunday sessions, or any session marked free |
| All sessions attended | Main and free together |
| Competitions entered | Internal or external; “Registered” and “Withdrew” don't count |
| Medals won | Gold, silver and bronze |
| Months at current rank | Full months since the last promotion |
| Bonus points | See below |

**Default rule:** main-session attendance at least **66%** AND at least **12** main sessions for a stripe (**30** for a belt). The minimum number of sessions stops someone being "ready" after a single session at 100%.

**Bonus points** are a plus shown on every profile: by default 1 per free session, 3 per competition entered, and an extra 5 / 3 / 2 for gold / silver / bronze. They never stop anyone being ready. To let extra effort count, add a second path such as *Main-session attendance at least 50 AND Bonus points at least 15*. Then an athlete is ready with either 66% attendance, or 50% attendance plus a strong record of free sessions and competitions.

The athlete profile and the promotion page show each path as a checklist (✓ met, ○ not yet), with the bonus breakdown underneath. Tracking starts on the date entered for the athlete's starting rank. After an award, the next period begins on the following day. The club scale covers adult white through black belts.

## Data and backups

The live SQLite file is `~/Library/Application Support/NU Grappling AMS/club.sqlite3`. To find it in Finder, press **Command+Shift+G** and enter `~/Library/Application Support/NU Grappling AMS/`. The adjacent `backups/` folder holds complete database copies.

- After each save the app creates an automatic backup. It keeps the latest 30, plus the last one of each day for 30 days and of each week for 26 weeks. Manual backups and copies made before a deletion, upgrade, or restore are always kept.
- **Off-Mac copy.** When iCloud Drive is turned on, the app copies the database once a day (on the first page you open) to `iCloud Drive/NU Grappling AMS Backups/club-YYYY-MM-DD.sqlite3` and keeps the last 30 days. Settings shows the latest copy. Set `NU_AMS_OFFSITE` to another folder (for example a Google Drive folder), or to `off`.
- To keep another copy, open **Settings → Create backup**, expand **Available backups**, choose **Download**, and copy the file to an external drive.
- To restore a journal, stop the server, open **Restore.command**, choose a backup, and type `RESTORE`. The app verifies the selected file and preserves the previous database before replacing it. Relaunch with **Start.command**.
- Earlier journals upgrade automatically at startup. A copy is saved before the upgrade. Older backups can also be restored and upgraded. Athlete names, coach notes, and custom session content retain their original wording.
- Backups contain athlete profiles and measurements. Store them somewhere private. Started with **Start.command**, the server accepts connections from this Mac only and can be used by local users who have access to the running server. **Start for phones.command** also accepts signed-in devices on the local network.

## Project files and tests

`app/` holds the database schema, migrations, business rules, and request handlers. `views/` contains the page templates. `public/` contains the styles and browser script. `test/` contains workflow and recovery tests.

Run `/usr/bin/ruby -EUTF-8 test/workflow_test.rb` from the project folder (or the same command with a newer Ruby). The tests create temporary databases. To run a separate practice journal, set `NU_AMS_DATA` to another directory. Set `NU_AMS_PORT` to use a different port.
