#!/bin/sh

# add more args here according to preference
ARGS="--volume=60"

notification(){
# change the icon to whatever you want. Make sure your notification server 
# supports it and already configured.

# Now it will receive argument so the user can rename the radio title
# to whatever they want

	notify-send "Playing now: " "$@" --icon=media-tape
}

menu(){
	printf "1. Lofi Girl\n"
	printf "2. RP Main Mix\n"
	printf "3. WRCT \n"
	printf "4. WCRB Classical 99.5\n"
}

main() {
	choice=$(menu | rofi -dmenu | cut -d. -f1)

	case $choice in
		1)
			notification "Lofi Girl ☕️🎶";
            URL="https://play.streamafrica.net/lofiradio"
			break
			;;
		2)
			notification "RP Main Mix 🎶";
            URL="http://stream.radioparadise.com/aac-320"
			break
			;;
		3)
			notification "WRCT 🎶";
            URL="https://streamalt.wrct.org/wrct-hi.mp3.m3u"
			break
			;;
		4)
			notification "WCRB Classical 99.5 🎶";
            URL="https://wgbh-live.streamguys1.com/classical-hi/"
			;;
	esac
    # run mpv with args and selected url
    # added title arg to make sure the pkill command kills only this instance of mpv
    mpv $ARGS --title="radio-mpv" $URL
}

pkill -f radio-mpv || main
