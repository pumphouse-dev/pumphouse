#!/bin/sh
# Squid sends one TLS name per line, or a dash when the client sent none.
while read -r name; do
  case "$name" in
    "" | "-") echo ERR ;;
    *) echo OK ;;
  esac
done
