#!/bin/bash
# Silver Wine test: sp-padenloop under +relay, to see where the pad watcher thread of xinput stops and whether
# the drivers fail on device names. The relay slows xinput enough that both bugs show in most 120 s runs.
#   sp-padrelay.sh <wine folder> <throwaway prefix> <32|64> <folder with sp-padenloop(-32).exe> [ms, default 120000]
# Use a copy of the Wine folder with sp-fakepad.c as its SDL2 (see there) and a prefix made for this test only:
# it writes relay filters into that prefix's HKCU\Software\Wine\Debug. It flaps the fake pad file every 20 ms.
# Prints the program's lines, the last relayed call of the watcher thread (the thread that calls
# MsgWaitForMultipleObjectsEx; a GetOverlappedResult(...,00000001) with no Ret is the stuck watcher) and the counts
# of "Failed to create child PDO" (hidclass), "failed to create gamepad device" (winexinput) and "failed to create
# device error" (winebus, only a FIXME) name collisions.
set -u; W=$1/bin/wine; WS=$1/bin/wineserver; export WINEPREFIX=$2; A=$3; X=$4; MS=${5:-120000}
[ $A = 32 ] && EXE=$X/sp-padenloop-32.exe || EXE=$X/sp-padenloop.exe
export SP_FAKEPAD=$WINEPREFIX.pads SP_FAKEPAD_MS=5 WINEDLLOVERRIDES="mscoree,mshtml=" DYLD_FALLBACK_LIBRARY_PATH=$1/lib:/usr/lib
L=$WINEPREFIX.relay-$A-$(date +%H%M%S); pads() { echo "$1" > $SP_FAKEPAD.new; mv -f $SP_FAKEPAD.new $SP_FAKEPAD; }
F="kernel32.CancelIoEx;kernel32.CloseHandle;kernel32.CreateFileW;kernel32.GetOverlappedResult;kernel32.ReadFile;kernel32.WaitForSingleObject;kernelbase.CancelIoEx;kernelbase.CloseHandle;kernelbase.CreateFileW;kernelbase.GetOverlappedResult;kernelbase.ReadFile;kernelbase.WaitForSingleObject;hid.HidD_GetPreparsedData;hid.HidD_GetProductString;hid.HidD_GetFeature;setupapi.SetupDiGetClassDevsW;setupapi.SetupDiEnumDeviceInterfaces;setupapi.SetupDiGetDeviceInterfaceDetailW;setupapi.SetupDiDestroyDeviceInfoList;user32.MsgWaitForMultipleObjectsEx;user32.DispatchMessageW;user32.EnumWindows;user32.PostMessageW"
pads 0; "$W" reg add 'HKCU\Software\Wine\Debug' /v RelayInclude /d "$F" /f > /dev/null 2>&1
"$W" reg add 'HKCU\Software\Wine\Debug' /v RelayFromInclude /d xinput1_4 /f > /dev/null 2>&1; "$WS" -w
pads 1; WINEDEBUG="+timestamp,+tid,+relay,+xinput,fixme-all,fixme+hid" "$W" "$EXE" $MS 1 0 12000 > $L.txt 2> $L.err & p=$!
for _ in $(seq 1 600); do grep -q ready $L.txt && break; kill -0 $p 2>/dev/null || break; sleep .05; done
( n=0; while kill -0 $p 2>/dev/null; do n=$((n+1)); case $((n % 4)) in 0|3) pads "r1 $n";; 1) pads 0;; 2) pads 1;; esac; sleep 0.02; done ) & fp=$!
wait $p; rc=$?; kill $fp 2>/dev/null; wait $fp 2>/dev/null; "$WS" -k; pads 0
t=$(grep ':Call user32.MsgWaitForMultipleObjectsEx' $L.err | awk -F: '{print $2}' | sort | uniq -c | sort -rn | head -1 | awk '{print $2}')
cat $L.txt; echo "rc=$rc watcher thread $t, its last relayed lines:"; grep ":$t:\(Call\|Ret \)" $L.err | tail -3 | cut -c1-160
echo "hidclass collisions $(grep -c 'err:hid:create_child_pdos' $L.err), winexinput collisions $(grep -c 'err:xinput:create_child_pdos' $L.err), winebus collisions $(grep -c 'fixme:hid:bus_create_hid_device failed' $L.err) (log $L.err)"
