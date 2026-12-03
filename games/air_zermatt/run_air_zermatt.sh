#!/usr/bin/env bash
set -euo pipefail

SC_LAYOUT="a:b3,b:b4,x:b5,y:b6,leftshoulder:b7,rightshoulder:b8,back:b11,start:b12,guide:b13,leftstick:b14,rightstick:b15,dpup:b16,dpdown:b17,dpleft:b18,dpright:b19,misc1:b2,paddle1:b21,paddle2:b20,paddle3:b23,paddle4:b22,leftx:a0,lefty:a1,rightx:a2,righty:a3,righttrigger:a8,lefttrigger:a9,platform:Linux,"
SC_CONFIG="030095bade2800000413000011010000,Wireless Steam Controller,${SC_LAYOUT}
03000000de2800000413000011010000,Wireless Steam Controller,${SC_LAYOUT}"

if [[ -n "${SDL_GAMECONTROLLERCONFIG:-}" ]]; then
	export SDL_GAMECONTROLLERCONFIG="${SDL_GAMECONTROLLERCONFIG}"$'\n'"${SC_CONFIG}"
else
	export SDL_GAMECONTROLLERCONFIG="${SC_CONFIG}"
fi

exec godot --path "$(dirname "$0")" "$@"
