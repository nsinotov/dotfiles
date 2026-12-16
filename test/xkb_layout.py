#!/usr/bin/env python3
"""Compare the XKB layout ua_ru with the macOS layout it is made from.

Usage: xkb_layout.py <macOS .keylayout> <keymap compiled for us,ua_ru>

The expected characters are read from the .keylayout. libxkbcommon, which xkbcli
brings along, says what a key of the compiled keymap types. Prints every
difference and exits with 1 when there is one.
"""

import ctypes
import html
import re
import sys

# The characters that Option types in both layouts; its other ones are macOS only
OPTION_CHARACTERS = "ёѣґіѳъїэхы,."

# XKB key name: macOS key code
KEYS = {"TLDE": 50, "LSGT": 10, "BKSL": 42}
for row, codes in {
    "AE": [18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24],
    "AD": [12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30],
    "AC": [0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39],
    "AB": [6, 7, 8, 9, 11, 45, 46, 43, 47, 44],
}.items():
    KEYS.update({f"{row}{i:02d}": code for i, code in enumerate(codes, 1)})
PLAIN_ALT = [f"AE{i:02d}" for i in range(1, 11)] + ["RTRN", "UP", "DOWN", "LEFT", "RGHT"]

# Modifiers: the level they select on a key with an Option character
LEVELS = {
    "": 0, "Shift+Lock": 0,
    "Shift": 1, "Lock": 1,
    "Alt": 2, "LevelThree": 2, "Shift+Lock+Alt": 2,
    "Shift+Alt": 3, "Shift+LevelThree": 3, "Lock+Alt": 3,
}
REAL_MODIFIERS = {"Alt": "Mod1", "LevelThree": "Mod5"}


def mac_layout(path):
    """{"base" | "shift" | "option" | "option shift" | "command": {key code: character}}"""
    # Not an XML parser: Python's has no XML 1.1. The first set is for all Apple keyboards.
    with open(path, encoding="utf-8") as file:
        text = file.read()
    actions = dict(re.findall(r'<action id="(\w+)">\s*<when state="none" output="([^"]*)"', text))
    maps = re.findall(r'<keyMap index="(\d+)">(.*?)</keyMap>', text[: text.index("</keyMapSet>")], re.S)
    maps = {
        int(index): {
            int(code): html.unescape(value if kind == "output" else actions.get(value, ""))
            for code, kind, value in re.findall(r'<key code="(\d+)" (output|action)="([^"]*)"', keys)
        }
        for index, keys in maps
    }
    # The numbers are those of the file's modifierMap
    return {"base": maps[0], "shift": maps[1], "option": maps[3], "option shift": maps[4], "command": maps[8]}


class Keymap:
    """What the keys of a compiled keymap type."""

    def __init__(self, path):
        self.lib = ctypes.CDLL("libxkbcommon.so.0")
        for name in ("xkb_context_new", "xkb_keymap_new_from_string", "xkb_state_new"):
            getattr(self.lib, name).restype = ctypes.c_void_p
        with open(path, "rb") as file:
            text = file.read()
        context = ctypes.c_void_p(self.lib.xkb_context_new(0))
        self.keymap = ctypes.c_void_p(self.lib.xkb_keymap_new_from_string(context, text, 1, 0))
        if not self.keymap:
            sys.exit("the keymap cannot be read")
        self.state = ctypes.c_void_p(self.lib.xkb_state_new(self.keymap))

    def press(self, key, modifiers="", group=1):
        """(the character or "", True when Alt is used up) for a key of a layout group"""
        mask = 0
        for name in filter(None, modifiers.split("+")):
            mask |= 1 << self.modifier(name)
        self.lib.xkb_state_update_mask(self.state, mask, 0, 0, 0, 0, group)
        code = self.lib.xkb_keymap_key_by_name(self.keymap, key.encode())
        character = self.lib.xkb_state_key_get_utf32(self.state, code)
        used = self.lib.xkb_state_mod_index_is_consumed(self.state, code, self.modifier("Alt"))
        return chr(character) if character else "", used == 1

    def modifier(self, name):
        return self.lib.xkb_keymap_mod_get_index(self.keymap, REAL_MODIFIERS.get(name, name).encode())


def main():
    mac, keymap = mac_layout(sys.argv[1]), Keymap(sys.argv[2])
    failures = []

    def expect(key, modifiers, expected, **options):
        actual = keymap.press(key, modifiers, **options)
        if actual != expected:
            failures.append(f"{key} with {modifiers or 'nothing'}: {actual}, expected {expected}")

    option_keys = [key for key, code in KEYS.items() if mac["option"].get(code) in set(OPTION_CHARACTERS)]
    if {mac["option"][KEYS[key]] for key in option_keys} != set(OPTION_CHARACTERS):
        failures.append("the macOS layout lacks an Option character")

    for key, code in KEYS.items():
        levels = [mac[name].get(code) for name in ("base", "shift", "option", "option shift")]
        if key in option_keys:
            for modifiers, level in LEVELS.items():
                expect(key, modifiers, (levels[level], True))
        else:
            # Alt is left for the application, and Caps Lock works on letters only
            caps = levels[1] if levels[0].isalpha() else levels[0]
            for modifiers, character in {"": levels[0], "Shift": levels[1], "Lock": caps, "Alt": levels[0]}.items():
                expect(key, modifiers, (character, False))

        # Ctrl + a letter is that of the Latin layout. macOS has Latin under Command.
        latin = mac["command"].get(code, "")
        if latin.isascii() and latin.isalpha():
            expect(key, "", (latin, False), group=0)
            expect(key, "Control", (chr(ord(latin) & 0x1F), key in option_keys))

    for key in PLAIN_ALT:
        expect(key, "Alt", (keymap.press(key)[0], False))

    print("\n".join(failures) or f"{len(KEYS)} keys, {len(option_keys)} of them with an Option character")
    sys.exit(bool(failures))


main()
