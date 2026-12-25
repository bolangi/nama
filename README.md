# Nama - lightweight audio workstation

## Description

Nama is a digital audio workstation (DAW) that can
run in a console or terminal, and has a simple GUI
for common tasks.

It is suitable for multitrack recording, effects-processing,
editing, mixing, and other audio tasks.  Nama uses Ecasound,
developed by Kai Vehmanen, for audio processing. Nama hosts
LADSPA and LV2 plugins, as well as Ecasound's built-in
effects and controllers. It runs with either JACK and ALSA.

With a few keystrokes you can extract or join desired
portions of a longer audio file.

Nama is integrated with klick, a metronome, and midish a
MIDI sequencer. With a tempo map, timeline positions can be
addressed by bar/beat/tick notation.

New projects begin with a mixer, and may include tracks with
multiple takes, buses, effects, sends, inserts, marks,
regions, fades, edits, sequences and submixes.  Mixdowns can
be rendered as wav, ogg, mp3, aac, flac, etc.

Nama has a full-featured command interpreter with TAB
completion, keyword help and command history. It provides
key bindings for rapidly repositioning the playback head,
adjusting mark positions and tweaking effect parameters.
 
The help system provides searchable access to documentation
for all Nama commands and shortcuts, and for LADSPA, LV2 and
Ecasound effects. In addition to executing its own commands,
Nama will pass commands to Ecasound, the midish MIDI
sequencer, the perl interpreter and the shell.

Nama has several templating options for project reuse:
Effect chains are presets for one or more effects. Effect
profiles (used to set up Nama's mastering network) are
templates for placing effects on multiple tracks. User
scripting provides another way to reuse functionality.

Project state is serialized as JSON files and the entire
project history is managed by Git. Projects can be branched,
tagged, and easily restored to earlier states. 

## [FAQ](https://htmlpreview.github.io/?https://github.com/bolangi/nama/blob/main/FAQ.html)

## Installation 

Refer to the appropriate INSTALL file for installing on
Debian, Fedora, Slint, Slack or Arch.

[Debian](https://raw.githubusercontent.com/bolangi/nama/main/INSTALL.debian)

[Fedora](https://raw.githubusercontent.com/bolangi/nama/main/INSTALL.fedora)

[Slint](https://raw.githubusercontent.com/bolangi/nama/main/INSTALL.slint)

[Slack](https://raw.githubusercontent.com/bolangi/nama/main/INSTALL.slack)

[Arch](https://raw.githubusercontent.com/bolangi/nama/main/INSTALL.arch)

## Copyright

Unless specified otherwise, this code is 2008 - 2026,
copyright Joel Roth

Nama is free software; you can redistribute it and/or modify
it under the terms of the Artistic License 2.0, included in
COPYING.

The bundled modified Tickit-derived modules retain their
original Perl licensing terms. See THIRD_PARTY_NOTICES for
their provenance, modifications, and applicable licenses.
