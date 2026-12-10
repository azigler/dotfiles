#!/bin/sh

source "$CONFIG_DIR/theme.sh"

register_wyvern() {
  local position=${1:-left}

  sketchybar --add item wyvern $position                         \
             --set wyvern script="$HOOK_DIR/wyvern.sh" \
                            icon="" \
                            label.drawing=off \
                            icon.color=$SECONDARY_COLOR \
                            click_script="$HOOK_DIR/wyvern.sh open" \
                            update_freq=5
}

if [ "$1" = "open" ]; then
    open -a "Wyvern"
    exit 0
fi

# Script logic that runs periodically
# Check if Wyvern is running
# Try multiple process name patterns since macOS app process names can vary
if pgrep -f "Wyvern" > /dev/null 2>&1; then
    # App is running - set icon color to red
     sketchybar --set wyvern icon.color=0xff780609
else
    # App is not running - set icon color to white (secondary color)
    sketchybar --set wyvern icon.color=$SECONDARY_COLOR
fi
