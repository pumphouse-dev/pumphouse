#!/bin/sh
# Squid sends the TLS name first on each line, or a dash when the client sent none, and then a field of its own.
while read -r name _; do
  case "$name" in
    *[!A-Za-z0-9.-]* | "" | "-") echo ERR ;;
    *) echo OK ;;
  esac
done
