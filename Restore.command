#!/bin/zsh
cd -- "${0:A:h}" || exit 1
export LANG=en_US.UTF-8
source ./find_ruby.sh
copy_path=$(/usr/bin/osascript -e 'POSIX path of (choose file with prompt "Choose an NU Grappling AMS backup (.sqlite3)")') || exit 0
print -r -- "Selected backup: $copy_path"
print -r -- 'Restoring replaces the entire journal. A separate copy of the current database will be saved first.'
read -r '?Stop the server and type RESTORE to continue: ' confirm
[[ "$confirm" == RESTORE ]] || exit 0
"$RUBY" -EUTF-8 server.rb restore "$copy_path"
result=$?
read -r '?Press Enter to finish.'
exit "$result"
