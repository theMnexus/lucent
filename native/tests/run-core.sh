#!/bin/zsh
# All parts of core-test: two at a time, then the part that measures time on its own.
cd "$(dirname "$0")/.."; R=${1:-$(python3 tests/photos.py folder)} || exit 1; export MallocLargeCache=0; fail=0
part() { perl -e 'alarm 60; exec @ARGV' nice -n 5 ./out/core-test "$R" $1 > out/t-$1.txt 2>&1; echo "$1 exit $?" >> out/t-$1.txt; }
(part list; part files; part render) & (part groups; part ipc; part review; part pages; part audit); wait; part load
for p in list files render groups review pages audit ipc load; do cat out/t-$p.txt; done | tr -d '\033' | sed 's/^\[0m//' | tee out/core-test.txt
! /usr/bin/grep -qE "FAIL|exit [1-9]" out/core-test.txt
