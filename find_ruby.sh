# Sourced by Start.command and Restore.command. Sets RUBY to the newest Ruby that has
# the libraries this app needs. macOS's own /usr/bin/ruby (2.6) is deprecated by Apple
# and may disappear in a future macOS, so a Homebrew Ruby is preferred when present:
#   brew install ruby && $(brew --prefix ruby)/bin/gem install webrick sqlite3
RUBY=""
for candidate in "$NU_AMS_RUBY" /opt/homebrew/opt/ruby/bin/ruby /usr/local/opt/ruby/bin/ruby /usr/bin/ruby; do
  [[ -n "$candidate" && -x "$candidate" ]] || continue
  if "$candidate" -e 'require "webrick"; require "sqlite3"' >/dev/null 2>&1; then
    RUBY="$candidate"
    break
  fi
done
if [[ -z "$RUBY" ]]; then
  print -r -- 'No Ruby with the webrick and sqlite3 libraries was found.'
  print -r -- 'Install Homebrew Ruby, then run:  gem install webrick sqlite3'
  RUBY=/usr/bin/ruby
fi
