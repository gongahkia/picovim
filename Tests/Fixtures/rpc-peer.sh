#!/bin/sh
# Exercise transport failures only. All editor behavior tests use real Neovim.
set -eu
test "$1" = --embed
echo "$$" > child.pid
case "$PICOVIM_TEST_PEER" in
    stall) ;;
    disconnect|reply)
        # Drain the small request to produce EOF instead of a socket reset.
        dd bs=4096 count=1 of=/dev/null 2>/dev/null
        if [ "$PICOVIM_TEST_PEER" = reply ]; then
            # MessagePack [1, 1, nil, 1] leaves an idle channel.
            printf '\224\001\001\300\001'
        fi
        exec 0<&- 1>&-
        ;;
    reset)
        dd bs=1 count=1 of=/dev/null 2>/dev/null
        echo 'early exit' >&2
        exit 17
        ;;
    *) exit 2 ;;
esac
exec sleep 10
