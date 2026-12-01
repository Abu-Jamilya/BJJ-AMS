# NU Grappling AMS

A local athlete management system for the NU grappling club. It runs on this Mac with Ruby, WEBrick, and SQLite. The browser interface, styles, and scripts work offline.

## Start the app

Double-click **Start.command** in Finder. Keep its Terminal window open and visit **http://127.0.0.1:4781** in your browser. Press **Control+C** in Terminal to stop the server. After installing a project update, stop the previous server and double-click **Start.command** again.

## Athletes and sessions

1. Open **Athletes → Add athlete**. Enter a name, current belt, stripes, and the date to start tracking this rank. Club, group, weight in kilograms, height in centimeters, and coach notes are optional.
2. Open **Sessions → Log session**. Set the topic, club, date, format, duration, attendance, and techniques covered. Use **Edit** on a saved session to correct it.
3. Open the athlete profile to see attendance, techniques, measurements, assessments, competitions, and rank history. **Assess** records the coach’s observation for a specific technique. To update or clear a measurement, choose **Edit**.
4. On an athlete profile, open **Tournament history → Add tournament**. Choose an existing event or create one with a name, date, and optional location. Enter the athlete’s medal, placing, or participation status. Use **Edit result** to correct it later. The same entry appears under **Competitions** alongside the rest of the team.

## Session templates

**Templates** includes Group No-Gi (90 minutes) and Open Mat (60 minutes). Edit either or choose **New template** to save a repeatable session with its own name, club, topic, format, duration, notes, techniques, and usual athletes.

Choose **Log session** on a template to start a new session dated today. Review the details, mark the athletes who actually attended, and save. An athlete’s appearance in a template does not count as a visit. Each saved session keeps the details used on that date.

## Belts and stripes

The default club thresholds are 12 visits and 3 distinct independent techniques for a stripe, and 30 visits and 6 techniques for the next belt after the fourth stripe. Adjust the thresholds in **Settings**. Both criteria must be met for a recommendation. The coach confirms each award and can record a reason for an early promotion.

Tracking starts on the date entered for the athlete’s starting rank. After an award, the next tracking period begins on the following calendar day. Each attended session counts once. A technique counts when its most recent assessment in the current period is **Independent** or **In sparring**. The club scale covers adult white through black belts.

## Data and backups

The live SQLite file is `~/Library/Application Support/NU Grappling AMS/club.sqlite3`. To find it in Finder, press **Command+Shift+G** and enter `~/Library/Application Support/NU Grappling AMS/`. The adjacent `backups/` folder holds complete database copies.

- After each save the app creates an automatic backup and retains the latest 30. Manual backups, pre-upgrade backups, and pre-restore copies are kept separately.
- To keep a copy off the Mac, open **Settings → Create backup**, expand **Available backups**, choose **Download**, and copy the file to an external drive.
- To restore a journal, stop the server, open **Restore.command**, choose a backup, and type `RESTORE`. The app verifies the selected file and preserves the previous database before replacing it. Relaunch with **Start.command**.
- Earlier journals upgrade automatically at startup. A copy is saved before the upgrade. Older backups can also be restored and upgraded. Athlete names, coach notes, and custom session content retain their original wording.
- Backups contain athlete profiles and measurements. Store them somewhere private. The server binds to the Mac’s loopback address and can be used by local users who have access to the running server.

## Project files and tests

`app/` holds the database schema, migrations, business rules, and request handlers. `views/` contains the page templates. `public/` contains the styles and browser script. `test/` contains workflow and recovery tests.

Run `/usr/bin/ruby -EUTF-8 test/workflow_test.rb` from the project folder. The tests create temporary databases. To run a separate practice journal, set `NU_AMS_DATA` to another directory. Set `NU_AMS_PORT` to use a different port.
