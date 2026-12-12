#!/usr/bin/env bash
# What an autofix run's Herdr terminal runs: the run's log as it is written,
# ending once the run lets go of its lock. The run itself stays in launchd's
# login session: Herdr's terminals can't reach the login keychain.
log="$1" lock="$2"
tail -n +1 -f "$log" &
tailer=$!
while [ -d "$lock" ]; do sleep 2; done
sleep 1
kill "$tailer" 2>/dev/null
