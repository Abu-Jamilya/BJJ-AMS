#!/bin/zsh
cd -- "${0:A:h}" || exit 1
export LANG=en_US.UTF-8
source ./find_ruby.sh
"$RUBY" -EUTF-8 server.rb --open
result=$?
if (( result != 0 )); then
  read -r '?The app could not start. Press Enter to close this window.'
fi
exit "$result"
