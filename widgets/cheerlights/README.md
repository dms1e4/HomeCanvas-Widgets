# CheerLights

[CheerLights](https://cheerlights.com) is one colour, shown by lights all over
the world, which anyone can change. This tile shows it as it is now, live,
with since when and the colours before it. Send out a new one with a touch,
or say **"hey canvas, make CheerLights purple"**.

- **On a big tile** (3×3, 4×3, 6×2 and up, with an account to send from) the
  eleven colours are on the tile itself, each big enough for a finger: touch
  one and it is sent. On a smaller tile, touch the tile and they open in a
  window.

- **Reading needs nothing.** The colour comes from the CheerLights broker
  (`mqtt.cheerlights.com`), which sends each change within a second or two,
  and what came before from ThingSpeak channel 1417. If the broker cannot be
  reached, ThingSpeak is read every 30 seconds until it can; the broker is
  tried again after 5 seconds, then 15, then a minute, then every 5 minutes.
- **Connected only while it is seen.** Under a video, behind Settings or with
  the screen dark, the tile lets go of the broker.
- **Sending is a post on Bluesky.** CheerLights has no other way to set it:
  people post `#cheerlights purple`, and its bridge reads the post. So to send
  a colour from the panel, give the tile a Bluesky handle and an
  **app password** (in Bluesky: Settings → Privacy and security → App
  passwords). Each colour sent is a post on that account. The password is
  sent only to Bluesky.
- **One colour every 30 seconds.** That is what CheerLights takes from each
  person; the picker counts down, and voice says how long is left.
- **By voice**, the account is the first CheerLights tile's that has one.
  "What colour is CheerLights?" says what it is, while a tile is watching.

The eleven colours are red, green, blue, cyan, white, old lace, purple,
magenta, yellow, orange and pink, with the spec's HEX values (green is
`#008000`, old lace `#fdf5e6`). A sentence names a colour by the CheerLights
sentence rule, which every CheerLights library follows: whole words, any
case, in the order said.

## The spec's files

`test/` holds copies of the [CheerLights spec](https://github.com/cheerlights/cheerlights-spec)'s
`colors.json`, `message-vectors.json`, `message-vectors-extra.json` and
`word-characters.json`, and the tests check the add-on against all of them.
To bring the add-on up to date with a new spec, copy them in again, then
write `cheerlights_words.dart` from `word-characters.json`, from this folder:

```sh
python3 - <<'PY'
import json
import textwrap

table = json.load(open("test/word-characters.json", encoding="utf-8"))


def ranges(name, key, about):
    numbers = ", ".join(str(n) for pair in table[key] for n in pair) + ","
    body = "\n".join("  " + line for line in textwrap.wrap(numbers, 76))
    return f"{about}\nconst List<int> {name} = [\n{body}\n];\n"


head = f"""// Generated from the CheerLights spec's word-characters.json (Unicode
// {table['unicode']}); do not edit. To bring it up to date, copy the spec's file into
// test/ and run the generator in this add-on's README.
"""
word = ranges(
    "cheerWordRanges",
    "word",
    "/// What the CheerLights sentence rule counts as a letter: Python's `\\w`, as\n"
    "/// inclusive code point ranges, sorted, each as two numbers.",
)
space = ranges(
    "cheerSpaceRanges",
    "space",
    '/// And as a space: Python\'s `\\s`, which may run between "old" and "lace".',
)
with open("cheerlights_words.dart", "w", encoding="utf-8") as f:
    f.write(f"{head}\n// dart format off\n{word}\n{space}// dart format on\n")
PY
```
