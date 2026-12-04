#!/usr/bin/env python3
"""Validate a Lamp Bible schema-version-1 presentation deck."""

from __future__ import annotations

import bisect
import json
import math
import os
import re
import stat
import sys
import unicodedata
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


LAYOUTS = {
    "title",
    "title-and-body",
    "scripture",
    "quotation",
    "two-column",
    "image",
    "closing",
    "blank",
}
BLOCK_KINDS = {
    "title",
    "subtitle",
    "body",
    "scripture",
    "quotation",
    "citation",
    "image",
    "caption",
    "chart",
}
HEX_COLOR = re.compile(r"^#[0-9A-Fa-f]{6}$")
CHART_GROUPINGS = {
    "book", "section", "rendering", "form", "grammar", "translation", "companion",
}
# Groupings whose values are not parts of one whole: each translation counts
# the whole again, and a companion is measured against chance. Neither makes a
# ring or a percentage.
CHART_NOT_PART_OF_WHOLE = {"translation", "companion"}
CHART_MEASURES = {"occurrences", "verses", "perThousandWords"}
# Verses are only countable where a division holds them: a book, a canon
# section and a translation do; a rendering or a grammatical value is a
# count of occurrences, and the verses behind it are not divided that way.
GROUPINGS_COUNTING_VERSES = {"book", "section", "translation"}
# How a chart is drawn. Absent means bars, and an unknown style is read as
# bars too, so a deck from a newer Lamp still opens on an older one.
CHART_STYLES = {"bars", "columns", "grid", "share", "card"}
# The grammatical features a chart by grammar, or a grammar filter, can name,
# by raw name and by the title `analyze_strongs` prints. Mirrors
# `LampGrammarFeature.named` in LampCore.
CHART_GRAMMAR_FEATURES = {
    "partOfSpeech": "Part of speech",
    "stem": "Stem",
    "form": "Form",
    "tense": "Tense",
    "voice": "Voice",
    "mood": "Mood",
    "person": "Person",
    "grammaticalCase": "Case",
    "number": "Number",
    "gender": "Gender",
    "state": "State",
}
# The figures a card can print in its slots, in the order a chooser offers
# them. Mirrors `LampStrongsCardFigure` in LampCore. A name that is not here
# is left out rather than refused, as an unknown style is.
CARD_FIGURES = (
    "occurrences",
    "verses",
    "books",
    "chapters",
    "sections",
    "perThousandWords",
    "differentWords",
    "forms",
    "commonest",
)
# How many figures a card prints. Mirrors `LampStrongsCardChoice.slots`.
CARD_SLOTS = 3
# Past this many books a grid cannot be read across a room.
CHART_READABLE_GRID_ROWS = 40
# Past this many slices a share cannot be told apart: the six largest and
# "Other". Mirrors `LampPresentationChart.shareSlices`.
CHART_READABLE_SLICES = 7
# Past this many bars a chart is hard to read from the back of a room. Mirrors
# `LampPresentationChart.readableBars`.
CHART_READABLE_BARS = 24

# What each layout actually draws. This mirrors `LampPresentationSlidePlan` in
# LampCore, which the renderer itself draws from; the two must agree, or this
# script will approve a slide the app then shows differently.
#
# A value is the set of block kinds drawn, with how many of each. `None` means
# every block of that kind is drawn.
LAYOUT_CAPACITY: dict[str, dict[str, int | None]] = {
    # A heading, one line under it, and any passages beneath those.
    "title": {
        "title": 1, "subtitle": 1, "body": 1, "scripture": None,
        "quotation": None, "citation": None,
    },
    "closing": {
        "title": 1, "subtitle": 1, "body": 1, "scripture": None,
        "quotation": None, "citation": None,
    },
    "title-and-body": {
        "title": 1, "subtitle": None, "body": None, "scripture": None,
        "quotation": None, "citation": None, "image": 1, "chart": 1, "caption": 1,
    },
    "scripture": {
        "scripture": None, "quotation": None, "body": None,
        "citation": None, "image": 1, "chart": 1, "caption": 1,
    },
    "quotation": {
        "scripture": None, "quotation": None, "body": None,
        "citation": None, "image": 1, "chart": 1, "caption": 1,
    },
    # Columns are grouped rather than counted; see `undrawn_in_columns`.
    "two-column": {},
    "image": {"title": 1, "image": 1, "chart": 1, "caption": 1, "citation": None},
    "blank": {
        "title": None, "subtitle": None, "body": None, "scripture": None,
        "quotation": None, "citation": None, "image": 1, "chart": 1, "caption": 1,
    },
}
# `title` and `closing` draw one line under the heading, from either kind.
SHARED_SUBTITLE_SLOT = {"title", "closing"}
# A slide draws one picture or one chart, never both: they take the same slot.
SHARED_PICTURE_SLOT = {"image", "chart"}
# Past this much text a slide is shrinking its own type to fit. Halved when an
# image takes the other half of the slide.
CROWDING_CEILING = 900
SPEAKER_NOTES_SOURCES = {"authored", "manuscript"}
TRANSITIONS = {"dissolve", "cut"}
REVEALS = {"together", "stepwise"}
TINTS = {"none", "duotone", "muted"}
MOTIONS = {"none", "drift"}
VIDEO_EXTENSIONS = {"mp4", "mov", "m4v"}
FIGURES = {"none", "timeline", "chiasm", "parallel", "map"}
# The most places a map names before its names crowd each other. Mirrors
# `LampPresentationDeckValidator.mostMapPlaces`.
MOST_MAP_PLACES = 16
# Below this, OpenBible.info's confidence in a site is drawn as uncertain.
# Mirrors `LampMapPlace.settledConfidence`.
SETTLED_CONFIDENCE = 500
MOST_TIMELINE_ENTRIES = 8
# A zoomed timeline: how many events a view shows, and how many the whole can
# hold. Mirrors `LampPresentationTimelineZoom`.
ZOOM_SPANS = range(2, MOST_TIMELINE_ENTRIES + 1)
DEFAULT_ZOOM_SPAN = 4
MOST_ZOOMED_EVENTS = 40
# The layouts that draw a figure. Mirrors `LampPresentationFigure.isDrawn`.
FIGURE_LAYOUTS = {"title-and-body", "blank", "scripture", "quotation"}
# What divides a timeline line's date from its event: a spaced dash or a bar.
# Mirrors `LampPresentationFigure.timelineSeparators`.
TIMELINE_SEPARATORS = (" \u2014 ", " \u2013 ", " - ", " | ")
# Forms of a layout, and the layouts each belongs to; mirrors
# `LampPresentationSlideVariant.layouts`.
VARIANTS = {
    "none": None,
    "statement": {"title", "closing"},
    "word": {"title", "closing"},
    "comparison": {"two-column"},
}
# How a comparison marks its columns (record 0105). Mirrors
# `LampPresentationComparisonMode`.
COMPARE_MODES = {"first", "majority", "each"}
# The most words a comparison reads in a column; past it the slide marks
# nothing. Mirrors `LampPresentationComparison.mostWords`.
COMPARISON_MOST_WORDS = 500
MOST_COLUMNS = 4
MANUSCRIPT_CHECKS = {"skip"}
# Notes can only follow writing Lamp holds.
MANUSCRIPT_SOURCE_KINDS = {"devotional", "writing"}
TYPOGRAPHY = {"verbatim"}
PLACEMENTS = {"background"}
# Lamp sets quotations on these layouts, so it adds the marks itself.
QUOTE_TYPOGRAPHY_LAYOUTS = {
    "quotation", "scripture", "title-and-body", "two-column", "title", "closing",
}
# Layouts that read their prose as passages, each closed by its citation.
QUOTE_GROUP_LAYOUTS = {"quotation", "scripture", "title-and-body", "title", "closing"}
# Passages under a title share the slide with its heading.
UNDER_TITLE_LAYOUTS = {"title", "closing"}
COLUMN_PROSE = {"body", "scripture", "quotation"}
QUOTE_MARKS = {'"', "\u201c", "\u201d"}


def has_typed_outer_quotation_marks(text: str) -> bool:
    """Mirrors `hasTypedOuterQuotationMarks`, which reads characters: a mark
    with a combining mark on it is no quotation mark to Lamp."""
    trimmed = (text or "").strip(SWIFT_WHITESPACE)

    def mark(index: int) -> bool:
        return trimmed[index] in QUOTE_MARKS and stands_alone(trimmed, index)

    if len(trimmed) < 2 or not mark(0) or not mark(len(trimmed) - 1):
        return False
    # Marks at both ends with another between them belong to the text.
    return not any(mark(index) for index in range(1, len(trimmed) - 1))


def quote_groups(blocks: list) -> list[tuple[int, int]]:
    """(quotations, citations) per group, reading the slide in order.

    Only quoted matter counts. A slide with a bulleted list, one quotation and
    its citation has one thing quoted, not two.
    """
    groups: list[tuple[int, int]] = []
    pending = 0
    for block in blocks:
        if not isinstance(block, dict):
            continue
        kind = block.get("kind")
        if kind in {"quotation", "scripture"}:
            pending += 1
        elif kind == "citation":
            groups.append((pending, 1))
            pending = 0
    if pending:
        groups.append((pending, 0))
    return groups


def extends_grapheme(ch: str) -> bool:
    """Whether `ch` joins the character before it, as Swift's characters
    (extended grapheme clusters) take it: a mark of any kind (Grapheme_Extend
    and SpacingMark, GB9 and GB9a); a zero-width non-joiner, a halfwidth
    sound mark, an emoji modifier or a tag (Grapheme_Extend's code points
    outside the marks); and a zero-width joiner (GB9)."""
    code = ord(ch)
    return (
        unicodedata.category(ch).startswith("M")
        or code in (0x200C, 0x200D, 0xFF9E, 0xFF9F)
        or 0x1F3FB <= code <= 0x1F3FF
        or 0xE0020 <= code <= 0xE007F
    )


# Unicode's Extended_Pictographic (emoji-data.txt, 15.1), as ranges: what a
# zero-width joiner joins into one emoji (GB11). Regional indicators and
# skin-tone modifiers fall between them. Broad blocks in its place joined
# what Swift doesn't and missed `🙂‍↔️` and `🐦‍⬛` (Codex, round 5 on item 8).
EXTENDED_PICTOGRAPHIC = (
    (0x00A9, 0x00A9), (0x00AE, 0x00AE), (0x203C, 0x203C), (0x2049, 0x2049), (0x2122, 0x2122),
    (0x2139, 0x2139), (0x2194, 0x2199), (0x21A9, 0x21AA), (0x231A, 0x231B), (0x2328, 0x2328),
    (0x2388, 0x2388), (0x23CF, 0x23CF), (0x23E9, 0x23F3), (0x23F8, 0x23FA), (0x24C2, 0x24C2),
    (0x25AA, 0x25AB), (0x25B6, 0x25B6), (0x25C0, 0x25C0), (0x25FB, 0x25FE), (0x2600, 0x2605),
    (0x2607, 0x2612), (0x2614, 0x2685), (0x2690, 0x2705), (0x2708, 0x2712), (0x2714, 0x2714),
    (0x2716, 0x2716), (0x271D, 0x271D), (0x2721, 0x2721), (0x2728, 0x2728), (0x2733, 0x2734),
    (0x2744, 0x2744), (0x2747, 0x2747), (0x274C, 0x274C), (0x274E, 0x274E), (0x2753, 0x2755),
    (0x2757, 0x2757), (0x2763, 0x2767), (0x2795, 0x2797), (0x27A1, 0x27A1), (0x27B0, 0x27B0),
    (0x27BF, 0x27BF), (0x2934, 0x2935), (0x2B05, 0x2B07), (0x2B1B, 0x2B1C), (0x2B50, 0x2B50),
    (0x2B55, 0x2B55), (0x3030, 0x3030), (0x303D, 0x303D), (0x3297, 0x3297), (0x3299, 0x3299),
    (0x1F000, 0x1F0FF), (0x1F10D, 0x1F10F), (0x1F12F, 0x1F12F), (0x1F16C, 0x1F171),
    (0x1F17E, 0x1F17F), (0x1F18E, 0x1F18E), (0x1F191, 0x1F19A), (0x1F1AD, 0x1F1E5),
    (0x1F201, 0x1F20F), (0x1F21A, 0x1F21A), (0x1F22F, 0x1F22F), (0x1F232, 0x1F23A),
    (0x1F23C, 0x1F23F), (0x1F249, 0x1F3FA), (0x1F400, 0x1F53D), (0x1F546, 0x1F64F),
    (0x1F680, 0x1F6FF), (0x1F774, 0x1F77F), (0x1F7D5, 0x1F7FF), (0x1F80C, 0x1F80F),
    (0x1F848, 0x1F84F), (0x1F85A, 0x1F85F), (0x1F888, 0x1F88F), (0x1F8AE, 0x1F8FF),
    (0x1F90C, 0x1F93A), (0x1F93C, 0x1F945), (0x1F947, 0x1FAFF), (0x1FC00, 0x1FFFD),
)
EXTENDED_PICTOGRAPHIC_STARTS = [low for low, _ in EXTENDED_PICTOGRAPHIC]


def is_pictographic(ch: str) -> bool:
    """Unicode's Extended_Pictographic: what a zero-width joiner joins into
    one emoji (GB11)."""
    code = ord(ch)
    index = bisect.bisect_right(EXTENDED_PICTOGRAPHIC_STARTS, code) - 1
    return index >= 0 and code <= EXTENDED_PICTOGRAPHIC[index][1]


def hangul_kind(ch: str):
    """A Hangul jamo's or syllable's part in a cluster (GB6 to GB8): L, V,
    T, LV or LVT; None for anything else."""
    code = ord(ch)
    if 0x1100 <= code <= 0x115F or 0xA960 <= code <= 0xA97C:
        return "L"
    if 0x1160 <= code <= 0x11A7 or 0xD7B0 <= code <= 0xD7C6:
        return "V"
    if 0x11A8 <= code <= 0x11FF or 0xD7CB <= code <= 0xD7FB:
        return "T"
    if 0xAC00 <= code <= 0xD7A3:
        return "LV" if (code - 0xAC00) % 28 == 0 else "LVT"
    return None


# Indic conjuncts (GB9c): a consonant, then a linker (a virama) with any
# extending marks around it, joins the next consonant to its character, as
# `क्ष` is one. Python's `unicodedata` has no Indic_Conjunct_Break, so these
# are Swift's own, read off `String.count` on macOS 27 code point by code
# point: a consonant joins `क्` and doesn't extend `a`; an extend joins
# between `क्` and `क` and extends `a` (Codex, round 3 on item 8). The six
# linkers are Devanagari's, Bengali's, Gujarati's, Oriya's, Telugu's and
# Malayalam's viramas; a linker joins consonants of any script.
INCB_LINKERS = frozenset((0x094D, 0x09CD, 0x0ACD, 0x0B4D, 0x0C4D, 0x0D4D))

INCB_CONSONANTS = (
    (0x0915, 0x0939), (0x0958, 0x095F), (0x0978, 0x097F), (0x0995, 0x09A8), (0x09AA, 0x09B0), (0x09B2, 0x09B2),
    (0x09B6, 0x09B9), (0x09DC, 0x09DD), (0x09DF, 0x09DF), (0x09F0, 0x09F1), (0x0A95, 0x0AA8), (0x0AAA, 0x0AB0),
    (0x0AB2, 0x0AB3), (0x0AB5, 0x0AB9), (0x0AF9, 0x0AF9), (0x0B15, 0x0B28), (0x0B2A, 0x0B30), (0x0B32, 0x0B33),
    (0x0B35, 0x0B39), (0x0B5C, 0x0B5D), (0x0B5F, 0x0B5F), (0x0B71, 0x0B71), (0x0C15, 0x0C28), (0x0C2A, 0x0C39),
    (0x0C58, 0x0C5A), (0x0D15, 0x0D3A), (0x1000, 0x102A), (0x103F, 0x103F), (0x1050, 0x1055), (0x105A, 0x105D),
    (0x1061, 0x1061), (0x1065, 0x1066), (0x106E, 0x1070), (0x1075, 0x1081), (0x108E, 0x108E), (0x1780, 0x17B3),
    (0x1A20, 0x1A54), (0x1B0B, 0x1B0C), (0x1B13, 0x1B33), (0x1B45, 0x1B4C), (0x1B83, 0x1BA0), (0x1BAE, 0x1BAF),
    (0x1BBB, 0x1BBD), (0xA989, 0xA98B), (0xA98F, 0xA9B2), (0xA9E0, 0xA9E4), (0xA9E7, 0xA9EF), (0xA9FA, 0xA9FE),
    (0xAA60, 0xAA6F), (0xAA71, 0xAA73), (0xAA7A, 0xAA7A), (0xAA7E, 0xAA7F), (0xAAE0, 0xAAEA), (0xABC0, 0xABDA),
    (0x10A00, 0x10A00), (0x10A10, 0x10A13), (0x10A15, 0x10A17), (0x10A19, 0x10A35), (0x11103, 0x11126),
    (0x11144, 0x11144), (0x11147, 0x11147), (0x11380, 0x11389), (0x1138B, 0x1138B), (0x1138E, 0x1138E),
    (0x11390, 0x113B5), (0x11900, 0x11906), (0x11909, 0x11909), (0x1190C, 0x11913), (0x11915, 0x11916),
    (0x11918, 0x1192F), (0x11A00, 0x11A00), (0x11A0B, 0x11A32), (0x11A50, 0x11A50), (0x11A5C, 0x11A83),
    (0x11F04, 0x11F10), (0x11F12, 0x11F33),
)

INCB_EXTENDS = (
    (0x0300, 0x036F), (0x0483, 0x0489), (0x0591, 0x05BD), (0x05BF, 0x05BF), (0x05C1, 0x05C2), (0x05C4, 0x05C5),
    (0x05C7, 0x05C7), (0x0610, 0x061A), (0x064B, 0x065F), (0x0670, 0x0670), (0x06D6, 0x06DC), (0x06DF, 0x06E4),
    (0x06E7, 0x06E8), (0x06EA, 0x06ED), (0x0711, 0x0711), (0x0730, 0x074A), (0x07A6, 0x07B0), (0x07EB, 0x07F3),
    (0x07FD, 0x07FD), (0x0816, 0x0819), (0x081B, 0x0823), (0x0825, 0x0827), (0x0829, 0x082D), (0x0859, 0x085B),
    (0x0897, 0x089F), (0x08CA, 0x08E1), (0x08E3, 0x0902), (0x093A, 0x093A), (0x093C, 0x093C), (0x0941, 0x0948),
    (0x0951, 0x0957), (0x0962, 0x0963), (0x0981, 0x0981), (0x09BC, 0x09BC), (0x09BE, 0x09BE), (0x09C1, 0x09C4),
    (0x09D7, 0x09D7), (0x09E2, 0x09E3), (0x09FE, 0x09FE), (0x0A01, 0x0A02), (0x0A3C, 0x0A3C), (0x0A41, 0x0A42),
    (0x0A47, 0x0A48), (0x0A4B, 0x0A4D), (0x0A51, 0x0A51), (0x0A70, 0x0A71), (0x0A75, 0x0A75), (0x0A81, 0x0A82),
    (0x0ABC, 0x0ABC), (0x0AC1, 0x0AC5), (0x0AC7, 0x0AC8), (0x0AE2, 0x0AE3), (0x0AFA, 0x0AFF), (0x0B01, 0x0B01),
    (0x0B3C, 0x0B3C), (0x0B3E, 0x0B3F), (0x0B41, 0x0B44), (0x0B55, 0x0B57), (0x0B62, 0x0B63), (0x0B82, 0x0B82),
    (0x0BBE, 0x0BBE), (0x0BC0, 0x0BC0), (0x0BCD, 0x0BCD), (0x0BD7, 0x0BD7), (0x0C00, 0x0C00), (0x0C04, 0x0C04),
    (0x0C3C, 0x0C3C), (0x0C3E, 0x0C40), (0x0C46, 0x0C48), (0x0C4A, 0x0C4C), (0x0C55, 0x0C56), (0x0C62, 0x0C63),
    (0x0C81, 0x0C81), (0x0CBC, 0x0CBC), (0x0CBF, 0x0CC0), (0x0CC2, 0x0CC2), (0x0CC6, 0x0CC8), (0x0CCA, 0x0CCD),
    (0x0CD5, 0x0CD6), (0x0CE2, 0x0CE3), (0x0D00, 0x0D01), (0x0D3B, 0x0D3C), (0x0D3E, 0x0D3E), (0x0D41, 0x0D44),
    (0x0D57, 0x0D57), (0x0D62, 0x0D63), (0x0D81, 0x0D81), (0x0DCA, 0x0DCA), (0x0DCF, 0x0DCF), (0x0DD2, 0x0DD4),
    (0x0DD6, 0x0DD6), (0x0DDF, 0x0DDF), (0x0E31, 0x0E31), (0x0E34, 0x0E3A), (0x0E47, 0x0E4E), (0x0EB1, 0x0EB1),
    (0x0EB4, 0x0EBC), (0x0EC8, 0x0ECE), (0x0F18, 0x0F19), (0x0F35, 0x0F35), (0x0F37, 0x0F37), (0x0F39, 0x0F39),
    (0x0F71, 0x0F7E), (0x0F80, 0x0F84), (0x0F86, 0x0F87), (0x0F8D, 0x0F97), (0x0F99, 0x0FBC), (0x0FC6, 0x0FC6),
    (0x102D, 0x1030), (0x1032, 0x1037), (0x1039, 0x103A), (0x103D, 0x103E), (0x1058, 0x1059), (0x105E, 0x1060),
    (0x1071, 0x1074), (0x1082, 0x1082), (0x1085, 0x1086), (0x108D, 0x108D), (0x109D, 0x109D), (0x135D, 0x135F),
    (0x1712, 0x1715), (0x1732, 0x1734), (0x1752, 0x1753), (0x1772, 0x1773), (0x17B4, 0x17B5), (0x17B7, 0x17BD),
    (0x17C6, 0x17C6), (0x17C9, 0x17D3), (0x17DD, 0x17DD), (0x180B, 0x180D), (0x180F, 0x180F), (0x1885, 0x1886),
    (0x18A9, 0x18A9), (0x1920, 0x1922), (0x1927, 0x1928), (0x1932, 0x1932), (0x1939, 0x193B), (0x1A17, 0x1A18),
    (0x1A1B, 0x1A1B), (0x1A56, 0x1A56), (0x1A58, 0x1A5E), (0x1A60, 0x1A60), (0x1A62, 0x1A62), (0x1A65, 0x1A6C),
    (0x1A73, 0x1A7C), (0x1A7F, 0x1A7F), (0x1AB0, 0x1ADD), (0x1AE0, 0x1AEB), (0x1B00, 0x1B03), (0x1B34, 0x1B3D),
    (0x1B42, 0x1B44), (0x1B6B, 0x1B73), (0x1B80, 0x1B81), (0x1BA2, 0x1BA5), (0x1BA8, 0x1BAD), (0x1BE6, 0x1BE6),
    (0x1BE8, 0x1BE9), (0x1BED, 0x1BED), (0x1BEF, 0x1BF3), (0x1C2C, 0x1C33), (0x1C36, 0x1C37), (0x1CD0, 0x1CD2),
    (0x1CD4, 0x1CE0), (0x1CE2, 0x1CE8), (0x1CED, 0x1CED), (0x1CF4, 0x1CF4), (0x1CF8, 0x1CF9), (0x1DC0, 0x1DFF),
    (0x200D, 0x200D), (0x20D0, 0x20F0), (0x2CEF, 0x2CF1), (0x2D7F, 0x2D7F), (0x2DE0, 0x2DFF), (0x302A, 0x302F),
    (0x3099, 0x309A), (0xA66F, 0xA672), (0xA674, 0xA67D), (0xA69E, 0xA69F), (0xA6F0, 0xA6F1), (0xA802, 0xA802),
    (0xA806, 0xA806), (0xA80B, 0xA80B), (0xA825, 0xA826), (0xA82C, 0xA82C), (0xA8C4, 0xA8C5), (0xA8E0, 0xA8F1),
    (0xA8FF, 0xA8FF), (0xA926, 0xA92D), (0xA947, 0xA951), (0xA953, 0xA953), (0xA980, 0xA982), (0xA9B3, 0xA9B3),
    (0xA9B6, 0xA9B9), (0xA9BC, 0xA9BD), (0xA9C0, 0xA9C0), (0xA9E5, 0xA9E5), (0xAA29, 0xAA2E), (0xAA31, 0xAA32),
    (0xAA35, 0xAA36), (0xAA43, 0xAA43), (0xAA4C, 0xAA4C), (0xAA7C, 0xAA7C), (0xAAB0, 0xAAB0), (0xAAB2, 0xAAB4),
    (0xAAB7, 0xAAB8), (0xAABE, 0xAABF), (0xAAC1, 0xAAC1), (0xAAEC, 0xAAED), (0xAAF6, 0xAAF6), (0xABE5, 0xABE5),
    (0xABE8, 0xABE8), (0xABED, 0xABED), (0xFB1E, 0xFB1E), (0xFE00, 0xFE0F), (0xFE20, 0xFE2F), (0xFF9E, 0xFF9F),
    (0x101FD, 0x101FD), (0x102E0, 0x102E0), (0x10376, 0x1037A), (0x10A01, 0x10A03), (0x10A05, 0x10A06),
    (0x10A0C, 0x10A0F), (0x10A38, 0x10A3A), (0x10A3F, 0x10A3F), (0x10AE5, 0x10AE6), (0x10D24, 0x10D27),
    (0x10D69, 0x10D6D), (0x10EAB, 0x10EAC), (0x10EFA, 0x10EFF), (0x10F46, 0x10F50), (0x10F82, 0x10F85),
    (0x11001, 0x11001), (0x11038, 0x11046), (0x11070, 0x11070), (0x11073, 0x11074), (0x1107F, 0x11081),
    (0x110B3, 0x110B6), (0x110B9, 0x110BA), (0x110C2, 0x110C2), (0x11100, 0x11102), (0x11127, 0x1112B),
    (0x1112D, 0x11134), (0x11173, 0x11173), (0x11180, 0x11181), (0x111B6, 0x111BE), (0x111C0, 0x111C0),
    (0x111C9, 0x111CC), (0x111CF, 0x111CF), (0x1122F, 0x11231), (0x11234, 0x11237), (0x1123E, 0x1123E),
    (0x11241, 0x11241), (0x112DF, 0x112DF), (0x112E3, 0x112EA), (0x11300, 0x11301), (0x1133B, 0x1133C),
    (0x1133E, 0x1133E), (0x11340, 0x11340), (0x1134D, 0x1134D), (0x11357, 0x11357), (0x11366, 0x1136C),
    (0x11370, 0x11374), (0x113B8, 0x113B8), (0x113BB, 0x113C0), (0x113C2, 0x113C2), (0x113C5, 0x113C5),
    (0x113C7, 0x113C9), (0x113CE, 0x113D0), (0x113D2, 0x113D2), (0x113E1, 0x113E2), (0x11438, 0x1143F),
    (0x11442, 0x11444), (0x11446, 0x11446), (0x1145E, 0x1145E), (0x114B0, 0x114B0), (0x114B3, 0x114B8),
    (0x114BA, 0x114BA), (0x114BD, 0x114BD), (0x114BF, 0x114C0), (0x114C2, 0x114C3), (0x115AF, 0x115AF),
    (0x115B2, 0x115B5), (0x115BC, 0x115BD), (0x115BF, 0x115C0), (0x115DC, 0x115DD), (0x11633, 0x1163A),
    (0x1163D, 0x1163D), (0x1163F, 0x11640), (0x116AB, 0x116AB), (0x116AD, 0x116AD), (0x116B0, 0x116B7),
    (0x1171D, 0x1171D), (0x1171F, 0x1171F), (0x11722, 0x11725), (0x11727, 0x1172B), (0x1182F, 0x11837),
    (0x11839, 0x1183A), (0x11930, 0x11930), (0x1193B, 0x1193E), (0x11943, 0x11943), (0x119D4, 0x119D7),
    (0x119DA, 0x119DB), (0x119E0, 0x119E0), (0x11A01, 0x11A0A), (0x11A33, 0x11A38), (0x11A3B, 0x11A3E),
    (0x11A47, 0x11A47), (0x11A51, 0x11A56), (0x11A59, 0x11A5B), (0x11A8A, 0x11A96), (0x11A98, 0x11A99),
    (0x11B60, 0x11B60), (0x11B62, 0x11B64), (0x11B66, 0x11B66), (0x11C30, 0x11C36), (0x11C38, 0x11C3D),
    (0x11C3F, 0x11C3F), (0x11C92, 0x11CA7), (0x11CAA, 0x11CB0), (0x11CB2, 0x11CB3), (0x11CB5, 0x11CB6),
    (0x11D31, 0x11D36), (0x11D3A, 0x11D3A), (0x11D3C, 0x11D3D), (0x11D3F, 0x11D45), (0x11D47, 0x11D47),
    (0x11D90, 0x11D91), (0x11D95, 0x11D95), (0x11D97, 0x11D97), (0x11EF3, 0x11EF4), (0x11F00, 0x11F01),
    (0x11F36, 0x11F3A), (0x11F40, 0x11F42), (0x11F5A, 0x11F5A), (0x13440, 0x13440), (0x13447, 0x13455),
    (0x1611E, 0x16129), (0x1612D, 0x1612F), (0x16AF0, 0x16AF4), (0x16B30, 0x16B36), (0x16F4F, 0x16F4F),
    (0x16F8F, 0x16F92), (0x16FE4, 0x16FE4), (0x16FF0, 0x16FF1), (0x1BC9D, 0x1BC9E), (0x1CF00, 0x1CF2D),
    (0x1CF30, 0x1CF46), (0x1D165, 0x1D169), (0x1D16D, 0x1D172), (0x1D17B, 0x1D182), (0x1D185, 0x1D18B),
    (0x1D1AA, 0x1D1AD), (0x1D242, 0x1D244), (0x1DA00, 0x1DA36), (0x1DA3B, 0x1DA6C), (0x1DA75, 0x1DA75),
    (0x1DA84, 0x1DA84), (0x1DA9B, 0x1DA9F), (0x1DAA1, 0x1DAAF), (0x1E000, 0x1E006), (0x1E008, 0x1E018),
    (0x1E01B, 0x1E021), (0x1E023, 0x1E024), (0x1E026, 0x1E02A), (0x1E08F, 0x1E08F), (0x1E130, 0x1E136),
    (0x1E2AE, 0x1E2AE), (0x1E2EC, 0x1E2EF), (0x1E4EC, 0x1E4EF), (0x1E5EE, 0x1E5EF), (0x1E6E3, 0x1E6E3),
    (0x1E6E6, 0x1E6E6), (0x1E6EE, 0x1E6EF), (0x1E6F5, 0x1E6F5), (0x1E8D0, 0x1E8D6), (0x1E944, 0x1E94A),
    (0x1F3FB, 0x1F3FF), (0xE0020, 0xE007F), (0xE0100, 0xE01EF),
)


# Prepend (GB9b): a mark that joins the character after it, as U+0600
# ARABIC NUMBER SIGN does a digit, unless that is a control. Swift's own,
# read off `String.count` on macOS 27 as the conjunct classes are (Codex,
# round 3 on the Mac's item 8).
PREPENDS = frozenset((
    0x0600, 0x0601, 0x0602, 0x0603, 0x0604, 0x0605, 0x06DD, 0x070F, 0x0890, 0x0891, 0x08E2, 0x0D4E, 0x110BD,
    0x110CD, 0x111C2, 0x111C3, 0x113D1, 0x1193F, 0x11941, 0x11A84, 0x11A85, 0x11A86, 0x11A87, 0x11A88, 0x11A89,
    0x11D46, 0x11F02,
))


def is_control(ch: str) -> bool:
    """Whether `ch` is a control to grapheme breaking (GB4, GB5): CR, LF,
    another control, a line or paragraph separator, or a format character
    that neither extends nor prepends."""
    category = unicodedata.category(ch)
    return category in ("Cc", "Zl", "Zp") or (
        category == "Cf" and ord(ch) not in PREPENDS and not extends_grapheme(ch)
    )


def in_ranges(code: int, ranges) -> bool:
    """Whether `code` lies in one of `ranges`, each first and last, sorted."""
    low, high = 0, len(ranges)
    while low < high:
        middle = (low + high) // 2
        first, last = ranges[middle]
        if code < first:
            high = middle
        elif code > last:
            low = middle + 1
        else:
            return True
    return False


# Letters by general category that are spacing marks to grapheme breaking
# (Grapheme_Cluster_Break=SpacingMark, GB9a): Thai and Lao SARA AM. Read as
# letters, `น้ำ` counted two characters where Swift counts one (Codex, round
# 6 on item 8).
SPACING_MARK_LETTERS = {0x0E33, 0x0EB3}


def stands_alone(text: str, index: int) -> bool:
    """Whether the code point at `index` is a whole character to Swift:
    nothing before it joins it and nothing after it extends it. Read a pair
    at a time, which is exact for a code point that is not itself a joiner,
    an emoji, a regional indicator, a Hangul jamo or an Indic consonant, as
    the quotation marks and the letters asked about here are not."""
    return (index == 0 or grapheme_count(text[index - 1:index + 1]) == 2) and (
        index + 1 >= len(text) or grapheme_count(text[index:index + 2]) == 2
    )


def grapheme_count(text: str) -> int:
    """How many characters Swift counts in `text` (`String.count`, its
    extended grapheme clusters), for a limit Swift applies, such as a
    design setting's 200: CR LF as one, and every other control a character
    of its own (GB4, GB5, `is_control`); a mark, a joiner, an emoji modifier
    or a tag with the character before (`extends_grapheme`); an emoji joined
    by a zero-width joiner to the one before (GB11); regional indicators in
    pairs, one flag each (GB12, GB13); a Hangul syllable's jamo together
    (GB6 to GB8); a prepended mark with the character after it (GB9b,
    `PREPENDS`); and an Indic conjunct's consonants together (GB9c,
    `INCB_CONSONANTS`). Unnormalized, as Swift counts. A mark newer than
    Python's Unicode data is counted as its own character here and is one
    with the character before to Swift."""
    count = 0
    previous = None
    pictographic = False
    indicators = 0
    # Where an Indic conjunct stands: None, after its consonant, or after a
    # linker following it, with only extends and linkers since.
    conjunct = None
    for ch in text:
        code = ord(ch)
        joins = False
        if previous is not None:
            if previous == "\r" and ch == "\n":
                joins = True
            elif is_control(previous) or is_control(ch):
                joins = False
            elif ord(previous) in PREPENDS:
                joins = True
            elif extends_grapheme(ch) or code in SPACING_MARK_LETTERS:
                joins = True
            elif previous == "\u200d" and pictographic and is_pictographic(ch):
                joins = True
            elif 0x1F1E6 <= code <= 0x1F1FF and indicators % 2 == 1:
                joins = True
            else:
                before, now = hangul_kind(previous), hangul_kind(ch)
                joins = (
                    (before == "L" and now in ("L", "V", "LV", "LVT"))
                    or (before in ("LV", "V") and now in ("V", "T"))
                    or (before in ("LVT", "T") and now == "T")
                    or (conjunct == "linked" and in_ranges(code, INCB_CONSONANTS))
                )
        if not joins:
            count += 1
            pictographic = is_pictographic(ch)
            indicators = 0
        elif is_pictographic(ch):
            pictographic = True
        elif (unicodedata.category(ch) == "Mc" or code in SPACING_MARK_LETTERS) and not in_ranges(code, INCB_EXTENDS):
            # A spacing mark isn't an extend: an emoji, then one, then a
            # joiner, joins nothing after it (GB11).
            pictographic = False
        indicators = indicators + 1 if 0x1F1E6 <= code <= 0x1F1FF else 0
        if in_ranges(code, INCB_CONSONANTS):
            conjunct = "consonant"
        elif code in INCB_LINKERS and conjunct is not None:
            conjunct = "linked"
        elif conjunct is not None and not in_ranges(code, INCB_EXTENDS):
            conjunct = None
        previous = ch
    return count


def finite_number(value) -> bool:
    """Whether `value` is a number Swift reads as a finite Double: an int
    too large for one is not, and is no error here (Codex, round 2 on item
    8)."""
    try:
        return math.isfinite(float(value))
    except OverflowError:
        return False


def characters(text: str) -> list[str]:
    """`text` as Lamp reads it to find emphasised words and to count a
    comparison's: composed (NFC), with whatever extends a character
    (`extends_grapheme`) kept with the one before it.

    Swift compares grapheme clusters by canonical equivalence and Python
    compares code points, so without this the two disagree on a decomposed
    accent, on pointed Hebrew, which has no composed forms, and on a word
    holding a joiner or non-joiner, as Persian does (Codex, round 3 on the
    slide design layer plan's item 3).

    What remains are the rules that need Unicode data the standard library
    lacks: an emoji joined to the one before by a ZWJ (GB11), a pair of
    regional indicators as one flag (GB12, GB13), a prepended mark (GB9b)
    and an Indic conjunct (GB9c). Each joins a character Swift reads as one
    and this as two; none is a letter or a number in a way that moves a word
    boundary, so they disagree only when emphasis names part of one.
    """
    result: list[str] = []
    for ch in unicodedata.normalize("NFC", text):
        if result and extends_grapheme(ch):
            result[-1] += ch
        else:
            result.append(ch)
    return result


def is_word_character(character: str) -> bool:
    return character[:1].isalnum()


def emphasis_matches(phrase: str, text: str) -> list[range]:
    """Where `phrase` appears in `text` as whole words, as character offsets,
    left to right and never overlapping. Mirrors `LampPresentationEmphasis`."""
    words = characters(phrase)
    chars = characters(text)
    if not words:
        return []
    found: list[range] = []
    start = 0
    while start + len(words) <= len(chars):
        end = start + len(words)
        if (
            chars[start:end] == words
            and not (start > 0 and is_word_character(chars[start - 1]) and is_word_character(words[0]))
            and not (end < len(chars) and is_word_character(chars[end]) and is_word_character(words[-1]))
        ):
            found.append(range(start, end))
            start = end
        else:
            start += 1
    return found


def emphasis_issues(block: dict, highlight_names: set[str]) -> tuple[list[str], list[str]]:
    """Errors for emphasis Lamp cannot read, and warnings, by the path of the
    entry within the block, for emphasis that will not be drawn as written.

    The second are warnings, never errors: Lamp refuses to save or sync a deck
    with errors, and rewording a slide must not make its deck unsavable.
    """
    emphasis = block.get("emphasis")
    if emphasis is None:
        return [], []
    if not isinstance(emphasis, list):
        return ["emphasis: expected an array of entries"], []
    errors: list[str] = []
    for index, entry in enumerate(emphasis):
        path = f"emphasis[{index}]"
        if not isinstance(entry, dict):
            errors.append(f"{path}: expected an object")
            continue
        if not isinstance(entry.get("text"), str):
            errors.append(f"{path}.text: expected the words to emphasise")
        if entry.get("highlight") is not None and not isinstance(entry.get("highlight"), str):
            errors.append(f"{path}.highlight: expected the name of a theme highlight")
        occurrence = entry.get("occurrence")
        if occurrence is not None and (not isinstance(occurrence, int) or isinstance(occurrence, bool)):
            errors.append(f"{path}.occurrence: expected a whole number")
    if errors or not emphasis:
        return errors, []
    if block.get("kind") in SHARED_PICTURE_SLOT:
        return [], [
            "emphasis: emphasis is drawn on words, and "
            f"a {block.get('kind')} block has none"
        ]

    warnings: list[str] = []
    text = block.get("text") if isinstance(block.get("text"), str) else ""
    taken = [False] * len(characters(text))
    for index, entry in enumerate(emphasis):
        path = f"emphasis[{index}]"
        phrase = entry["text"]
        if not phrase:
            warnings.append(f"{path}: name the words to emphasise")
            continue
        name = entry.get("highlight")
        # Names compare as Swift compares strings, canonically.
        if name is not None and unicodedata.normalize("NFC", name) not in highlight_names:
            warnings.append(
                f"{path}: the theme has no highlight named {name!r}, so these words "
                "take the accent colour"
            )
        matches = emphasis_matches(phrase, text)
        if not matches:
            warnings.append(
                f"{path}: {phrase!r} is not in this block's text as whole words, so "
                "nothing is emphasised; copy the words exactly as the text has them"
            )
            continue
        occurrence = entry.get("occurrence")
        if occurrence is not None and not 1 <= occurrence <= len(matches):
            warnings.append(
                f"{path}: count occurrences from 1" if occurrence < 1 else
                f"{path}: {phrase!r} appears {len(matches)} time(s) in this block's text, "
                f"so occurrence {occurrence} emphasises nothing"
            )
            continue
        drawn = matches if occurrence is None else [matches[occurrence - 1]]
        overlaps = False
        for match in drawn:
            if any(taken[offset] for offset in match):
                overlaps = True
            else:
                for offset in match:
                    taken[offset] = True
        if overlaps:
            warnings.append(
                f"{path}: {phrase!r} overlaps words an earlier entry emphasises, so it "
                "is not drawn there"
            )
    return [], warnings


def relative_luminance(value: str) -> float | None:
    if not HEX_COLOR.match(value or ""):
        return None
    rgb = int(value[1:], 16)
    channels = []
    for shift in (16, 8, 0):
        channel = ((rgb >> shift) & 0xFF) / 255
        channels.append(
            channel / 12.92 if channel <= 0.03928 else ((channel + 0.055) / 1.055) ** 2.4
        )
    return 0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2]


def contrast_ratio(first: str, second: str) -> float | None:
    a, b = relative_luminance(first), relative_luminance(second)
    if a is None or b is None:
        return None
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)


def line_split(line: str):
    """Where a line divides at its first spaced dash or bar, as (before,
    after), or None. Mirrors `LampPresentationFigure.timelineSplit`."""
    found = [line.find(sep) for sep in TIMELINE_SEPARATORS if line.find(sep) != -1]
    if not found:
        return None
    start = min(found)
    sep = next(s for s in TIMELINE_SEPARATORS if line.find(s) == start)
    if start > 0 and start + len(sep) < len(line):
        return line[:start], line[start + len(sep):]
    return None


_PLACES = None


def places() -> list[dict]:
    """The places a map can name, as Lamp ships them (OpenBible.info Bible
    Geocoding Data, CC BY 4.0), from `places.json` beside this script."""
    global _PLACES
    if _PLACES is None:
        document = json.loads((Path(__file__).resolve().parent / "places.json").read_text(encoding="utf-8"))
        _PLACES = [dict(zip(document["fields"], row)) for row in document["places"]]
    return _PLACES


def place_key(name: str) -> str:
    """A name as Lamp compares it: trimmed, ignoring case and accents."""
    decomposed = unicodedata.normalize("NFD", name.strip(SWIFT_WHITESPACE))
    return "".join(c for c in decomposed if unicodedata.category(c) != "Mn").casefold()


def place_label(place: dict) -> str:
    """A place's name as a map prints it, without OpenBible's number."""
    name = place["name"]
    head, _, tail = name.rpartition(" ")
    return head if head and tail.isdigit() else name


def match_place(name: str):
    """("place", place), ("ambiguous", [places]) or ("unknown", None).
    Mirrors `LampMapPlaces.match`."""
    key = place_key(name)
    named = [p for p in places() if place_key(p["name"]) == key]
    if len(named) == 1:
        return "place", named[0]
    # Numbered places of the name, and places English Bibles call by it,
    # together: one is the place, more is ambiguous.
    candidates = {p["id"]: p for p in places() if place_key(place_label(p)) == key and place_label(p) != p["name"]}
    candidates.update({p["id"]: p for p in places() if any(place_key(o) == key for o in p["otherNames"])})
    found = sorted(candidates.values(), key=lambda p: p["name"])
    if not found:
        return "unknown", None
    return ("place", found[0]) if len(found) == 1 else ("ambiguous", found)


# Lamp's closest map, in degrees of latitude. Mirrors `LampMapFrame.closest`.
CLOSEST_MAP = 1.0


def too_close_to_tell_apart(a: dict, b: dict) -> bool:
    """Mirrors `LampMapFrame.tooCloseToTellApart`."""
    squeeze = math.cos((a["latitude"] + b["latitude"]) / 2 * math.pi / 180)
    across = (a["longitude"] - b["longitude"]) * squeeze
    up_down = a["latitude"] - b["latitude"]
    return math.hypot(across, up_down) < CLOSEST_MAP / 60


def map_warnings(lines: list[str], path: str) -> list[str]:
    """Mirrors `LampPresentationDeckValidator.mapIssues`."""
    found: list[str] = []
    drawn: list[tuple[int, dict]] = []
    if len(lines) > MOST_MAP_PLACES:
        found.append(
            f"{path}: a map of {len(lines)} places is too crowded to read; keep it to {MOST_MAP_PLACES}, "
            "or split it across slides"
        )
    for index, line in enumerate(lines):
        split = line_split(line)
        name = (split[0] if split else line).strip(SWIFT_WHITESPACE)
        kind, value = match_place(name)
        where = f"map line {index + 1}, \u201c{name}\u201d,"
        if kind == "unknown":
            found.append(
                f"{path}: {where} is not a place Lamp knows, so it is left off the map; name it as "
                "OpenBible.info does (the find_place tool looks it up)"
            )
        elif kind == "ambiguous":
            named = ", ".join(f"{p['name']} ({p['firstVerse']})" for p in value[:4])
            found.append(f"{path}: {where} names more than one place, so it is left off the map; name one of {named}")
        elif value["confidence"] < SETTLED_CONFIDENCE:
            found.append(
                f"{path}: {where} is drawn as an uncertain site: OpenBible.info's confidence in this "
                f"location is {value['confidence'] // 10}%; say so in the talk, or leave it off"
            )
        if kind == "place":
            drawn.append((index, value))
    for offset, (index, place) in enumerate(drawn):
        near = next(((i, p) for i, p in drawn[:offset] if too_close_to_tell_apart(p, place)), None)
        if near:
            found.append(
                f"{path}: map lines {near[0] + 1} and {index + 1}, {near[1]['name']} and {place['name']}, "
                "are too close together to tell apart on a map; their names are set off to the side"
            )
    return found


def timeline_split(line: str) -> bool:
    """Whether a timeline line has a date and an event either side of a
    separator. Mirrors `LampPresentationFigure.timelineSplit`."""
    found = [line.find(sep) for sep in TIMELINE_SEPARATORS if line.find(sep) != -1]
    if not found:
        return False
    start = min(found)
    sep = next(s for s in TIMELINE_SEPARATORS if line.find(s) == start)
    return start > 0 and start + len(sep) < len(line)


# What Lamp trims, at a line's ends or a value's: Foundation's
# whitespacesAndNewlines, exactly. Python's own strip() differs both ways: it
# keeps the zero-width space, which Lamp trims, and takes away the
# information separators U+001C to U+001F, which Lamp keeps. So every trim
# here names this set. And what ends a line: Swift's Character.isNewline.
SWIFT_WHITESPACE = (
    "\t\n\v\f\r \x85\xa0\u1680\u2000\u2001\u2002\u2003\u2004\u2005\u2006"
    "\u2007\u2008\u2009\u200a\u200b\u2028\u2029\u202f\u205f\u3000"
)
SWIFT_NEWLINE = re.compile("\r\n|[\n\r\v\f\x85\u2028\u2029]")


def figure_lines(text: str) -> list[str]:
    """A figure's lines as Lamp reads them. Mirrors `listItemRuns`."""
    lines = (line.strip(SWIFT_WHITESPACE) for line in SWIFT_NEWLINE.split(text))
    return [line for line in lines if line]


def shown_text_length(block: dict, layout) -> int:
    """How much of a block's text the slide shows at once: a zoomed
    timeline's `span` longest events, else all of it. Mirrors
    `LampPresentationBlock.shownTextLength(on:)`."""
    text = block.get("text") if isinstance(block.get("text"), str) else ""
    span = drawn_zoom_span(block, layout)
    if span is None:
        return len(text)
    return sum(sorted((len(line) for line in figure_lines(text)), reverse=True)[:span])


def drawn_zoom(block: dict, layout) -> bool:
    """Whether `block` is drawn as a zoomed timeline on `layout`. Mirrors
    `LampPresentationBlock.drawnZoom(on:)`."""
    return drawn_zoom_span(block, layout) is not None


def drawn_zoom_span(block: dict, layout):
    """The span a zoomed timeline is drawn with on `layout`, or None."""
    if block.get("kind") != "body" or block.get("figure") != "timeline" or layout not in FIGURE_LAYOUTS:
        return None
    zoom = block.get("zoom")
    if zoom is None:
        return None
    span = zoom.get("span") if isinstance(zoom, dict) else None
    if isinstance(span, float) and span.is_integer() and abs(span) < 2 ** 53:
        span = int(span)
    if not isinstance(span, int) or isinstance(span, bool) or not -(2 ** 63) <= span < 2 ** 63:
        span = DEFAULT_ZOOM_SPAN
    span = min(max(span, ZOOM_SPANS.start), ZOOM_SPANS.stop - 1)
    text = block.get("text") if isinstance(block.get("text"), str) else ""
    return span if len(figure_lines(text)) > span else None


def nothing_to_light(slide: dict) -> bool:
    """Whether a slide surely has no emphasis to light last: none written,
    or only in zoomed timelines, which are lit throughout, and no
    comparison to mark. Swift also finds nothing where emphasis names words
    the text lacks; that is left to it."""
    # A comparison marks words, unless a column is too long to (record 0105).
    if (
        slide.get("variant") == "comparison" and slide.get("layout") == "two-column"
        and not comparison_is_too_long_to_mark(slide)
    ):
        return False
    blocks = slide.get("blocks") if isinstance(slide.get("blocks"), list) else []
    # A composed slide draws a figure as its lines, so any of its words can
    # light.
    composed = composed_plan(slide, blocks)
    if composed is not None:
        # A held picture's or chart's emphasis lights nothing (records 0080
        # and 0094).
        return not any(
            blocks[index].get("emphasis") for index in composed["drawn"]
            if blocks[index].get("kind") not in ("image", "chart")
        )
    def drawn_map(block: dict) -> bool:
        # A map prints its places' names plain.
        return (
            block.get("kind") == "body" and block.get("figure") == "map"
            and slide.get("layout") in FIGURE_LAYOUTS
            and bool(figure_lines(block.get("text") if isinstance(block.get("text"), str) else ""))
        )

    return not any(
        isinstance(block, dict) and block.get("emphasis")
        and not drawn_zoom(block, slide.get("layout")) and not drawn_map(block)
        for block in blocks
    )


def zoom_issues(zoom, block: dict, block_path: str) -> tuple[list[str], list[str]]:
    """Errors and warnings for a timeline's zoom. Mirrors `zoomIssues`; a
    zoom Lamp cannot read is drawn with what it can, so its shape is an error
    here only."""
    path = f"{block_path}.zoom"
    errors: list[str] = []
    warnings: list[str] = []
    # Lamp reads a zoom it cannot make sense of as the default one, and
    # still warns of what that draws.
    if not isinstance(zoom, dict):
        errors.append(f"{path}: expected {{\"span\": 2-8, \"from\": n, \"through\": n}}")
        zoom = {}

    def number(key, default=None):
        # As Swift's JSONDecoder reads an Int: a whole number, written with
        # or without a point, that fits in 64 bits.
        value = zoom.get(key)
        if isinstance(value, bool):
            return default
        # A float only where it is exact: past 2**53 Python has already
        # rounded what was written, which Swift may have refused.
        if isinstance(value, float) and value.is_integer() and abs(value) < 2 ** 53:
            value = int(value)
        if isinstance(value, int) and -(2 ** 63) <= value < 2 ** 63:
            return value
        return default

    for key in ("span", "from", "through"):
        if zoom.get(key) is not None and number(key) is None:
            errors.append(f"{path}.{key}: expected a whole number")
    if block.get("kind") != "body" or block.get("figure") != "timeline":
        return errors, [f"{path}: only a timeline zooms; this block is drawn without it"]
    span = number("span", DEFAULT_ZOOM_SPAN)
    drawn_span = min(max(span, ZOOM_SPANS.start), ZOOM_SPANS.stop - 1)
    if span not in ZOOM_SPANS:
        warnings.append(
            f"{path}.span: a zoomed view shows {ZOOM_SPANS.start} to {ZOOM_SPANS.stop - 1} events; "
            f"this one is drawn showing {drawn_span}"
        )
    text = block.get("text") if isinstance(block.get("text"), str) else ""
    count = len(figure_lines(text))
    if count <= drawn_span:
        warnings.append(
            f"{path}: a view of {drawn_span} events shows all {count} of this timeline, "
            "so it is drawn whole without zooming"
        )
        return errors, warnings
    for key in ("from", "through"):
        value = number(key)
        if value is not None and not 1 <= value <= count:
            warnings.append(
                f"{path}.{key}: the timeline's events are numbered 1 to {count}; {value} is held to the nearer end"
            )
    start, end = number("from"), number("through")
    if start is not None and end is not None and start > end:
        warnings.append(
            f"{path}: a zoom's from comes after its through, so only event {min(max(start, 1), count)} is explored"
        )
    return errors, warnings


def figure_warnings(figure: str, block: dict, block_path: str) -> list[str]:
    path = f"{block_path}.figure"
    if block.get("kind") != "body":
        return [f"{path}: only a body block is drawn as a figure; this one is drawn as it is"]
    text = block.get("text") if isinstance(block.get("text"), str) else ""
    lines = figure_lines(text)
    found: list[str] = []
    if figure == "timeline":
        if block.get("zoom") is not None:
            if len(lines) > MOST_ZOOMED_EVENTS:
                found.append(
                    f"{path}: a timeline of {len(lines)} events is too long to show whole, even as marks "
                    f"along a line; keep a zoomed timeline to {MOST_ZOOMED_EVENTS}, or split it across slides"
                )
        elif len(lines) > MOST_TIMELINE_ENTRIES:
            found.append(
                f"{path}: a timeline of {len(lines)} events is too crowded to read across a slide; "
                f"keep it to {MOST_TIMELINE_ENTRIES}, zoom it, or split it across slides"
            )
        undated = [str(i + 1) for i, line in enumerate(lines) if not timeline_split(line)]
        if undated:
            found.append(
                f"{path}: timeline line {', '.join(undated)} has no date: write each as a date, "
                "a spaced dash, and the event, such as \u201cc. 1000 BC \u2014 David king in Jerusalem\u201d"
            )
    elif figure == "map":
        found.extend(map_warnings(lines, path))
    elif figure == "chiasm" and len(lines) < 3:
        found.append(f"{path}: a chiasm needs at least three lines: a pair and its centre, or two pairs")
    elif figure == "parallel" and len(lines) % 2 == 1:
        found.append(
            f"{path}: parallel lines go in pairs, and the last line here has no partner; it is drawn on its own"
        )
    return found


def undrawn_in_columns(blocks: list) -> list[tuple[int, str]]:
    return read_columns(blocks)[1]


def comparison_word_count(text: str) -> int:
    """How many words a comparison reads in `text`: runs of word characters,
    an apostrophe between two of them kept inside a word. Mirrors
    `LampPresentationComparison.words(in:)`, character by character as
    emphasis reads them (`characters`), so a combining mark, such as pointed
    Hebrew's, stays in its letter's word."""
    chars = characters(text)
    count, index = 0, 0
    while index < len(chars):
        if not is_word_character(chars[index]):
            index += 1
            continue
        count += 1
        while index < len(chars) and (
            is_word_character(chars[index])
            or (chars[index] in ("'", "\u2019") and 0 < index < len(chars) - 1
                and is_word_character(chars[index - 1]) and is_word_character(chars[index + 1]))
        ):
            index += 1
    return count


def comparison_is_too_long_to_mark(slide: dict) -> bool:
    """Whether a comparison has a column reading more than
    COMPARISON_MOST_WORDS, so marks nothing, in every mode (record 0105).
    Mirrors core's `comparisonIsTooLongToMark`."""
    if slide.get("variant") != "comparison" or slide.get("layout") not in VARIANTS["comparison"]:
        return False
    blocks = slide.get("blocks") if isinstance(slide.get("blocks"), list) else []
    rest = [None if is_background(block) else block for block in blocks]
    columns = read_columns(rest)[0][:MOST_COLUMNS]
    if len(columns) < 2:
        return False
    return any(
        sum(
            comparison_word_count(blocks[i]["text"]) for i in column["indexes"]
            if blocks[i].get("kind") in COLUMN_PROSE and isinstance(blocks[i].get("text"), str)
        ) > COMPARISON_MOST_WORDS
        for column in columns
    )


def column_count(blocks: list) -> int:
    """How many columns a column slide draws, up to four. Mirrors
    `plan.columnGroups.count`, which a comparison needs two of."""
    rest = [None if is_background(block) else block for block in blocks]
    return min(len(read_columns(rest)[0]), MOST_COLUMNS)


def read_columns(blocks: list) -> tuple[list[dict], list[tuple[int, str]]]:
    """Mirror of Lamp's two-column reading.

    A `subtitle` opens a column and names it; everything after it is that
    column's until the next subtitle opens another. Inside a headed column a
    citation closes the passage it follows rather than the column, so a column
    can credit a writer and then the verse that answers him, each passage drawn
    with its own citation.

    With no subtitles, every prose block is a column of its own and a citation
    attributes the column it follows. Only the first four columns are drawn.
    """
    kinds = [b.get("kind") if isinstance(b, dict) else None for b in blocks]
    uses_headings = "subtitle" in kinds
    columns: list[dict] = []
    undrawn: list[tuple[int, str]] = []
    title_taken = False
    # Prose read since the last citation, waiting to be attributed.
    pending: list[int] = []

    def close(citation: int | None) -> None:
        """Closes what has been read into the open column as one passage."""
        nonlocal pending
        if not pending or not columns:
            return
        columns[-1]["indexes"].extend(pending)
        columns[-1]["prose"] += len(pending)
        if citation is not None:
            columns[-1]["indexes"].append(citation)
        pending = []

    for index, kind in enumerate(kinds):
        if kind is None:
            continue
        if kind == "title":
            if title_taken:
                undrawn.append((index, kind))
            title_taken = True
        elif kind == "subtitle":
            # Whatever is still open belongs to the column being left.
            close(None)
            columns.append({"indexes": [index], "prose": 0, "cited": False})
        elif kind in COLUMN_PROSE:
            if uses_headings and columns:
                pending.append(index)
            else:
                columns.append({"indexes": [index], "prose": 1, "cited": False})
        elif kind == "citation":
            if uses_headings:
                if pending:
                    close(index)
                else:
                    undrawn.append((index, str(kind)))
            elif columns and columns[-1]["prose"] and not columns[-1]["cited"]:
                columns[-1]["indexes"].append(index)
                columns[-1]["cited"] = True
            else:
                undrawn.append((index, str(kind)))
        else:
            undrawn.append((index, str(kind)))
    # A column may end on an unattributed passage, which still draws.
    close(None)
    for column in columns[MOST_COLUMNS:]:
        undrawn.extend((index, str(kinds[index])) for index in column["indexes"])
    return columns, sorted(set(undrawn))


FRAME_ALIGNS = {"leading", "center", "trailing"}
# The layouts that draw a picture or chart beside the words.
SIDE_PICTURE_LAYOUTS = {"title-and-body", "blank", "scripture", "quotation", "image"}
FRAME_ANCHORS = {"top", "middle", "bottom"}
FRAMED_KINDS = {"title", "subtitle", "body", "scripture", "quotation", "citation", "caption"}
FRAME_SIZES = (14, 160)
FRAME_TOLERANCE = 0.0001


def frame_number(frame: object, key: str):
    value = frame.get(key) if isinstance(frame, dict) else None
    if not isinstance(value, (int, float)) or isinstance(value, bool):
        return None
    try:
        finite = math.isfinite(value)
    except OverflowError:
        # An integer too large for a double, which Lamp reads as a number it
        # can't use either.
        return None
    return value if finite else None


def frame_name_key(name: object):
    """A frame's name as Swift compares it: trimmed, and one string however
    its accents are composed, since Swift's strings compare canonically."""
    if not isinstance(name, str):
        return None
    trimmed = unicodedata.normalize("NFC", name).strip(SWIFT_WHITESPACE)
    return trimmed or None


def frame_name(frame: object):
    return frame_name_key(frame.get("name")) if isinstance(frame, dict) else None


def frame_geometry_valid(frame: object) -> bool:
    x, y, width, height = (frame_number(frame, key) for key in ("x", "y", "width", "height"))
    if None in (x, y, width, height):
        return False
    return 0 <= x <= 1 and 0 <= y <= 1 and 0 < width <= 1 and 0 < height <= 1


def frame_lies_on_slide(frame: object) -> bool:
    if not frame_geometry_valid(frame):
        return False
    # Starting inside the slide, as core's `liesOnSlide`.
    return (
        frame_number(frame, "x") < 1
        and frame_number(frame, "y") < 1
        and frame_number(frame, "x") + frame_number(frame, "width") <= 1 + FRAME_TOLERANCE
        and frame_number(frame, "y") + frame_number(frame, "height") <= 1 + FRAME_TOLERANCE
    )


def composition_frames(slide: dict) -> list:
    composition = slide.get("composition")
    frames = composition.get("frames") if isinstance(composition, dict) else None
    return frames if isinstance(frames, list) else []


def drawn_frames(frames: list) -> list[tuple[int, str]]:
    """The frames Lamp draws: the first of each name, if it lies on the
    slide. Mirrors core's `LampPresentationComposition.drawnFrames`."""
    seen: set[str] = set()
    drawn: list[tuple[int, str]] = []
    for index, frame in enumerate(frames):
        name = frame_name(frame)
        if name is None or name in seen:
            continue
        seen.add(name)
        if frame_lies_on_slide(frame):
            drawn.append((index, name))
    return drawn


def rule_reach(frame: dict):
    """How far a frame's rule and the ring it is judged over reach past its
    words, in design units: twice the gap and the bar. Mirrors core's
    `LampPresentationFrameRule.reach`; None where the frame has no rule."""
    rule = frame.get("rule") if isinstance(frame, dict) else None
    if not isinstance(rule, dict):
        return None
    weight = frame_number(rule, "weight")
    weight = RULE_DEFAULT_WEIGHT if weight is None else min(max(weight, RULE_WEIGHTS[0]), RULE_WEIGHTS[1])
    return 2 * RULE_GAP + weight


def with_rule_reach(frame: dict) -> dict:
    """The frame grown on every side by its rule's reach, across on the
    1,200-unit grid and down on the 900. Mirrors core's `withRuleReach`."""
    reach = rule_reach(frame)
    x, y, width, height = (frame_number(frame, key) for key in ("x", "y", "width", "height"))
    if reach is None or None in (x, y, width, height):
        return frame
    across, down = reach / 1200, reach / 900
    return {"x": x - across, "y": y - down, "width": width + 2 * across, "height": height + 2 * down}


def refusal_reason(refusal: tuple) -> str:
    """Why a picture or chart a composed slide carries isn't drawn, and what
    to do. Mirrors core's `LampPresentationComposedPlan.Refusal.reason`."""
    kind, name = refusal
    if kind == "unframed":
        return "it names no frame. Give it a frame of its own to hold it beside the words, or move it to another slide"
    if kind == "undrawn-frame":
        return f"the slide draws no frame named '{name}'. Name a frame the slide draws, one of its own"
    if kind == "words-in-frame":
        return (
            f"frame '{name}' would hold words other than its caption. A frame holding a picture or chart holds "
            "only it and its caption; name another frame for the words, or give it a frame of its own"
        )
    if kind == "overlaps":
        return f"its frame overlaps frame '{name}'. Keep a frame holding a picture or chart clear of the others"
    if kind == "within-rule-reach":
        return (
            f"frame '{name}''s rule can reach into its frame. Keep a frame holding a picture or chart clear of a "
            f"rule by the rule's weight and {2 * RULE_GAP} design units"
        )
    if kind == "rule-reaches":
        return (
            f"its frame's rule can reach into frame '{name}'. Keep a frame holding a picture or chart, with its "
            f"rule, clear of the others by the rule's weight and {2 * RULE_GAP} design units, or take its rule away"
        )
    if kind == "not-beside":
        return (
            "a frame holds only the picture or chart the slide's layout draws beside its words, and this is "
            "not it. Move it to another slide"
        )
    return (
        "a frame holds only the picture or chart the slide's layout draws beside its words, and this layout "
        "draws none. Choose a layout that does, such as title-and-body, or move it to another slide"
    )


def composed_plan(slide: dict, blocks: list):
    """Which frame each block is drawn in, or None where the slide has no
    frame Lamp draws. Mirrors core's `LampPresentationSlide.composedPlan`,
    a frame holding the picture the layout draws beside the words among it
    (record 0080)."""
    if slide.get("composition") is None:
        return None
    all_frames = composition_frames(slide)
    frames = drawn_frames(all_frames)
    if not frames:
        return None
    names = [name for _, name in frames]
    # The picture behind, a design's still among them (record 0127).
    background = background_index(blocks, design_still(slide))
    # The layout's picture or chart beside the words: the first that isn't
    # behind the slide, on a layout with a place for one.
    side = next(
        (
            index for index, block in enumerate(blocks)
            if isinstance(block, dict) and block.get("kind") in ("image", "chart") and not is_background(block)
        ),
        None,
    ) if slide.get("layout") in SIDE_PICTURE_LAYOUTS else None
    # A caption credits the picture its layout gives it to: where the layout
    # has a picture or chart beside the words, its first caption is that
    # one's, and goes with it. Mirrors core's `besideCaption`.
    beside_caption = next(
        (
            index for index, block in enumerate(blocks)
            if isinstance(block, dict) and block.get("kind") == "caption" and nonempty(block.get("text"))
        ),
        None,
    ) if side is not None else None

    def place(holding):
        placed: dict[str, list[int]] = {name: [] for name in names}
        ignored: list[int] = []
        strays: list[int] = []
        credit = None
        caption = None
        previous = None
        # Words that join another frame never join the picture's.
        others = [name for name in names if name != holding]
        for index, block in enumerate(blocks):
            if not isinstance(block, dict) or block.get("kind") not in BLOCK_KINDS:
                continue
            if is_background(block):
                if index != background:
                    ignored.append(index)
                continue
            kind = block.get("kind")
            if kind not in FRAMED_KINDS:
                if holding is None or index != side:
                    ignored.append(index)
                continue
            if not nonempty(block.get("text")):
                continue
            raw = block.get("frame")
            named = (frame_name_key(raw) or "") if isinstance(raw, str) else None
            if holding is not None and index == beside_caption:
                caption = index
                if named is not None and named != holding and named in placed:
                    placed[named].append(index)
                    previous = named
                else:
                    if named is not None and named not in placed:
                        strays.append(index)
                    placed[holding].append(index)
                continue
            if named is not None and named in placed:
                if named == holding:
                    return None
                placed[named].append(index)
                previous = named
                continue
            if named is None and index == beside_caption:
                ignored.append(index)
                continue
            if named is None and kind == "caption" and background is not None and side is None and credit is None:
                credit = index
                continue
            if named is not None:
                strays.append(index)
            home = previous or (others[0] if others else None)
            if home is None:
                return None
            placed[home].append(index)
            previous = home
        return placed, ignored, strays, credit, caption

    # The frame that holds the picture beside the words, where one may, and
    # why each picture or chart that isn't held is not.
    refusals: dict[int, tuple] = {}
    holding = None
    for index, block in enumerate(blocks):
        if not isinstance(block, dict) or block.get("kind") not in ("image", "chart") or is_background(block):
            continue
        raw = block.get("frame")
        named = frame_name_key(raw) if isinstance(raw, str) else None
        if index != side:
            refusals[index] = ("no-side-slot" if side is None else "not-beside", None)
        elif named is None:
            refusals[index] = ("unframed", None)
        elif named not in names:
            refusals[index] = ("undrawn-frame", named)
        else:
            frame = next(all_frames[i] for i, name in frames if name == named)
            rest = [(i, name) for i, name in frames if name != named]
            overlapping = next((name for i, name in rest if frames_overlap(frame, all_frames[i])), None)
            # A picture that plays a video or clip is held as a still one
            # is, and plays where it is drawn. Mirrors core (0069, amended).
            if overlapping is not None:
                refusals[index] = ("overlaps", overlapping)
            else:
                holding = named
    placing = place(holding)
    if placing is None and holding is not None:
        refusals[side] = ("words-in-frame", holding)
    # A rule is drawn only beside words, so its reach counts only where its
    # frame draws some, as the blocks are placed with the picture held.
    # Mirrors core (record 0080).
    if placing is not None and holding is not None:
        placed_words = placing[0]
        frame = next(all_frames[i] for i, name in frames if name == holding)
        rest = [(i, name) for i, name in frames if name != holding]
        reaching = next(
            (name for i, name in rest if placed_words[name] and frames_overlap(frame, with_rule_reach(all_frames[i]))),
            None,
        )
        reached = next(
            (name for i, name in rest if frames_overlap(with_rule_reach(frame), all_frames[i])), None
        ) if placed_words[holding] else None
        if reaching is not None:
            refusals[side] = ("within-rule-reach", reaching)
            placing = None
        elif reached is not None:
            refusals[side] = ("rule-reaches", reached)
            placing = None
    held = holding if placing is not None else None
    if placing is None:
        placing = place(None)
    placed, ignored, strays, credit, caption = placing
    picture = side if held is not None else None
    return {
        "frames": [(index, name, placed[name]) for index, name in frames],
        "held": next(((index, name, side) for index, name in frames if name == held), None),
        "picture_caption": caption,
        "ignored": ignored,
        "refusals": {index: refusal for index, refusal in refusals.items() if index in ignored},
        "strays": strays,
        "background": background,
        "drawn": {index for name in names for index in placed[name]}
        | ({credit} if credit is not None else set())
        | ({picture} if picture is not None else set()),
    }


# Readability (record 0071): a frame's ink, backing and rule.
FRAME_COLOR_NAMES = ("foreground", "background", "accent")
BACKING_FORMS = ("auto", "shade", "plate")
BACKING_FITS = ("text", "frame")
RULE_EDGES = ("leading", "top", "bottom")
BACKING_PADDINGS = (0, 64)
BACKING_RADII = (0, 48)
BACKING_OPACITIES = (0, 1)
RULE_WEIGHTS = (1, 16)
RULE_DEFAULT_WEIGHT = 6
# The room between a frame's words and its rule, in design units. Mirrors
# core's `LampPresentationFrameRule.gap`.
RULE_GAP = 16
# Mirrors core's `hexHighlightNameMessage`: a frame naming such a highlight
# gets the colour the name spells.
HEX_HIGHLIGHT_NAME = (
    "a highlight's name spelled as a colour is read as that colour wherever a frame names it, "
    "never as this highlight; give it a word for a name"
)
FRAME_COLOURS = "name foreground, background, accent or one of the theme's highlights, or give #RRGGBB"


def frame_color(theme: object, named: object):
    """The #RRGGBB a frame's ink or a backing's color names, or None.
    Mirrors core's `LampPresentationTheme.frameColor`: a hex spelling is the
    colour it spells, never a highlight named so, and a highlight's name
    compares as Swift compares strings, canonically."""
    if not isinstance(named, str):
        return None
    theme = theme if isinstance(theme, dict) else {}
    keys = {"foreground": "foregroundColor", "background": "backgroundColor", "accent": "accentColor"}
    if named in keys:
        return theme.get(keys[named])
    if HEX_COLOR.fullmatch(named):
        return named
    highlights = theme.get("highlights")
    if isinstance(highlights, dict):
        wanted = unicodedata.normalize("NFC", named)
        for name, value in highlights.items():
            if isinstance(name, str) and unicodedata.normalize("NFC", name) == wanted:
                return value
    return None


def frames_overlap(a: dict, b: dict) -> bool:
    """Whether two frames share any area; frames that only touch don't,
    edges within FRAME_TOLERANCE counting as touching, so 0.1 + 0.2 meets
    0.3. Mirrors core's `LampPresentationFrame.overlaps`."""
    ax, ay, aw, ah = (frame_number(a, key) for key in ("x", "y", "width", "height"))
    bx, by, bw, bh = (frame_number(b, key) for key in ("x", "y", "width", "height"))
    if None in (ax, ay, aw, ah, bx, by, bw, bh):
        return False
    t = FRAME_TOLERANCE
    return ax < bx + bw - t and bx < ax + aw - t and ay < by + bh - t and by < ay + ah - t


def plain_number(value) -> str:
    return str(int(value)) if float(value).is_integer() else str(value)


def blocks_of(slide: dict) -> list:
    return slide.get("blocks") if isinstance(slide.get("blocks"), list) else []


def asks_for_cover(frame: dict) -> bool:
    """Whether a frame's backing lays a cover however quiet the picture
    under its words is: a shade, a plate, or an opacity above 0, the floor
    under Lamp's own (record 0071). Mirrors core's
    `LampPresentationFrame.asksForCover` (record 0106)."""
    backing = frame.get("backing")
    if not isinstance(backing, dict):
        return False
    form = backing.get("form") if backing.get("form") in BACKING_FORMS else "auto"
    opacity = frame_number(backing, "opacity")
    return form != "auto" or (opacity is not None and opacity > BACKING_OPACITIES[0])


def readability_issues(
    frame: dict, theme: object, frame_path: str, grounds: object = None, stands_a_chart: bool = False
) -> list[str]:
    """Mirrors core's `readabilityIssues`: every fault a warning, since Lamp
    draws a default for each. Colours are named by the slide's drawn
    `theme`; the grounds Lamp chooses between are `grounds`', the deck's."""
    grounds = theme if grounds is None else grounds
    warnings: list[str] = []

    def warn(at: str, message: str) -> None:
        warnings.append(f"{frame_path}.{at}: {message}")

    def colour(at: str, holder: dict, key: str, what: str, otherwise: str) -> None:
        value = holder.get(key)
        if value is None:
            return
        if not isinstance(value, str):
            warn(at, f"this frame's {what} isn't a colour Lamp can read; {FRAME_COLOURS}. {otherwise}")
        elif frame_color(theme, value) is None:
            warn(at, f"{value!r} is not a colour Lamp knows; {FRAME_COLOURS}. {otherwise}")

    def word(at: str, holder: dict, key: str, known: tuple, what: str, otherwise: str) -> None:
        value = holder.get(key)
        choices = ", ".join(known[:-1]) + " or " + known[-1]
        if value is None:
            return
        if not isinstance(value, str):
            warn(at, f"this frame's {what} isn't a word Lamp can read; use {choices}. {otherwise}")
        elif value not in known:
            warn(at, f"{value!r} is not a {what} Lamp draws; use {choices}. {otherwise}")

    def number(at: str, holder: dict, key: str, bounds: tuple, what: str, drawn: str) -> None:
        value = holder.get(key)
        span = f"{bounds[0]} to {bounds[1]}"
        if value is None:
            return
        read = frame_number(holder, key)
        if read is None:
            warn(at, f"this frame's {what} isn't a number Lamp can read; it runs from {span}. {drawn}")
        elif not bounds[0] <= read <= bounds[1]:
            warn(at, f"a frame's {what} runs from {span}. {drawn}")

    def drawn(holder: dict, key: str, bounds: tuple, default) -> str:
        value = frame_number(holder, key)
        return plain_number(default if value is None else min(max(value, bounds[0]), bounds[1]))

    colour("ink", frame, "ink", "ink", "Lamp chooses this frame's ink")
    named = frame_color(theme, frame.get("ink"))
    if isinstance(named, str) and isinstance(grounds, dict):
        ratios = [
            contrast_ratio(named, grounds.get(key, ""))
            for key in ("foregroundColor", "backgroundColor")
        ]
        ratios = [ratio for ratio in ratios if ratio is not None]
        if ratios and all(ratio < 4.5 for ratio in ratios):
            warn(
                "ink",
                "this frame's ink reaches 4.5:1 on neither of the theme's grounds, so Lamp will use "
                "its own wherever the ink doesn't read; give an ink that does, or a backing color it reads on",
            )

    backing = frame.get("backing")
    if backing is not None and not isinstance(backing, dict):
        warn(
            "backing",
            "this frame's backing isn't an object Lamp can read; give form, fit, padding, radius, color "
            "and opacity in one. Lamp covers the picture as reading needs",
        )
    if isinstance(backing, dict):
        # A held chart's plate reads none of form, fit and opacity, which its
        # own warning says in place of these (record 0094).
        if not stands_a_chart:
            word("backing.form", backing, "form", BACKING_FORMS, "backing form", "This frame's backing is auto")
            word("backing.fit", backing, "fit", BACKING_FITS, "backing fit", "This frame's backing fits its text")
        # A shade, and Lamp's own cover, lie around the words shown; only a
        # plate fills its frame (record 0071).
        form = backing.get("form") if backing.get("form") in BACKING_FORMS else "auto"
        if not stands_a_chart and backing.get("fit") in BACKING_FITS and form != "plate":
            warn(
                "backing.fit",
                f"a backing's fit is a plate's; this frame's {form} lies around its words whatever its fit. "
                "Make it a plate to fill the frame",
            )
        number(
            "backing.padding", backing, "padding", BACKING_PADDINGS, "backing padding",
            f"This frame's is drawn at {drawn(backing, 'padding', BACKING_PADDINGS, 24)} design units",
        )
        number(
            "backing.radius", backing, "radius", BACKING_RADII, "backing radius",
            f"This frame's is drawn at {drawn(backing, 'radius', BACKING_RADII, 0)} design units",
        )
        colour("backing.color", backing, "color", "backing color", "Lamp chooses the backing's colour")
        if not stands_a_chart:
            number(
                "backing.opacity", backing, "opacity", BACKING_OPACITIES, "backing opacity",
                "It is the least cover Lamp lays, never the most",
            )

    rule = frame.get("rule")
    if rule is not None and not isinstance(rule, dict):
        warn(
            "rule",
            "this frame's rule isn't an object Lamp can read; give its edge and weight in one. "
            "This frame has no rule",
        )
    if isinstance(rule, dict):
        word("rule.edge", rule, "edge", RULE_EDGES, "rule edge", "This frame's rule stands at its leading edge")
        number(
            "rule.weight", rule, "weight", RULE_WEIGHTS, "rule weight",
            f"This frame's is drawn at {drawn(rule, 'weight', RULE_WEIGHTS, 6)} design units",
        )
    return warnings


# Type tokens (records 0066 and 0104): each role's weights, and the ranges
# Lamp clamps to. A passage, a label and a citation go no heavier than
# semibold, so their emphasis, drawn bold, is always heavier than the words
# around it.
TYPE_WEIGHTS = {
    "heading": ["regular", "medium", "semibold", "bold", "heavy"],
    "body": ["regular", "medium", "semibold"],
    "label": ["regular", "medium", "semibold"],
    "citation": ["regular", "medium", "semibold"],
}
TYPE_CASES = {"none", "uppercase", "small-caps"}
TYPE_TRACKING = (-0.02, 0.25)
TYPE_LEADING = (0.0, 0.5)
TYPE_SCALE = (1.0, 3.5)


def type_number(value: object):
    """A number Lamp reads, or None: not a true or false, and finite."""
    return frame_number({"value": value}, "value")


def clamped(value: float, bounds: tuple[float, float]) -> float:
    return min(max(value, bounds[0]), bounds[1])


def type_issues(tokens: dict, path: str) -> list[str]:
    """Mirrors core's `typeIssues`: what Lamp won't draw, or draws other
    than written, of type tokens at `path`. A value Lamp doesn't draw is
    read as absent, so the layer before gives it; a number out of range is
    clamped. Every one is a warning."""
    warnings: list[str] = []
    for role in ("heading", "body", "label", "citation"):
        style = tokens.get(role)
        if style is None:
            continue
        at = f"{path}.{role}"
        if not isinstance(style, dict):
            warnings.append(
                f"{at}: a role's type is an object of weight, case, tracking and leading; "
                "this one isn't, so it is read as if absent"
            )
            continue
        names = TYPE_WEIGHTS[role]
        allowed = ", ".join(names[:-1]) + " or " + names[-1]
        weight = style.get("weight")
        if weight is not None:
            if not isinstance(weight, str):
                warnings.append(f"{at}.weight: a weight is a word: {allowed}. This one is read as if absent")
            elif weight not in names:
                warnings.append(
                    f"{at}.weight: a {role} is set {allowed}, so its emphasis, drawn bold, is heavier than "
                    f"the words around it; {weight!r} is read as if absent"
                    if weight in TYPE_WEIGHTS["heading"]
                    else f"{at}.weight: {weight!r} is not a weight Lamp sets; use {allowed}. "
                    "It is read as if absent"
                )
        case = style.get("case")
        if case is not None:
            if role == "body":
                warnings.append(
                    f"{at}.case: body text is never set in capitals or small capitals: uppercase would "
                    "erase the difference between LORD and Lord. A subtitle or caption takes one under label. "
                    "This case is read as if absent"
                )
            elif not isinstance(case, str) or case not in TYPE_CASES:
                warnings.append(f"{at}.case: a case is none, uppercase or small-caps; this one is read as if absent")
        tracking = style.get("tracking")
        if tracking is not None:
            if role == "body":
                warnings.append(
                    f"{at}.tracking: tracking is drawn on headings, labels and citations; body text keeps its "
                    "spacing, and this is read as if absent"
                )
            elif type_number(tracking) is None:
                warnings.append(
                    f"{at}.tracking: tracking is a number of em from -0.02 to 0.25; this one is read as if absent"
                )
            elif not TYPE_TRACKING[0] <= tracking <= TYPE_TRACKING[1]:
                warnings.append(
                    f"{at}.tracking: tracking runs from -0.02 to 0.25 em; this is set at "
                    f"{clamped(tracking, TYPE_TRACKING):g}"
                )
        leading = style.get("leading")
        if leading is not None:
            if role not in ("body", "label"):
                warnings.append(
                    f"{at}.leading: leading is set on body text and labels; a {role} keeps Lamp's, and this is "
                    "read as if absent"
                )
            elif type_number(leading) is None:
                warnings.append(
                    f"{at}.leading: leading is a fraction of the size from 0 to 0.5; this one is read as if absent"
                )
            elif not TYPE_LEADING[0] <= leading <= TYPE_LEADING[1]:
                warnings.append(
                    f"{at}.leading: leading runs from 0 to 0.5 of the size; this is set at "
                    f"{clamped(leading, TYPE_LEADING):g}"
                )
    scale = tokens.get("scale")
    if scale is not None:
        if type_number(scale) is None:
            warnings.append(
                f"{path}.scale: a heading's scale is a number from {TYPE_SCALE[0]:g} to {TYPE_SCALE[1]:g}; "
                "this one is read as if absent"
            )
        elif not TYPE_SCALE[0] <= scale <= TYPE_SCALE[1]:
            warnings.append(
                f"{path}.scale: a heading's scale, its size over the frame's prose, runs from {TYPE_SCALE[0]:g} "
                f"to {TYPE_SCALE[1]:g}; this is set at {clamped(scale, TYPE_SCALE):g}"
            )
    return warnings


def type_value_issues(value: object, path: str) -> list[str]:
    """A `type` wherever it stands: read as absent where it isn't an object."""
    if value is None:
        return []
    if not isinstance(value, dict):
        return [
            f"{path}: type is an object of heading, body, label and citation, and a scale; "
            "this one isn't, so it is read as if absent"
        ]
    return type_issues(value, path)


def slide_theme_issues(theme: dict, ground: str, path: str) -> list[str]:
    """Mirrors core's `slideThemeIssues` (record 0065): what Lamp won't draw
    of a slide's own theme, held to the deck theme's floors on the slide's
    ground. Every one is a warning: a value Lamp can't draw leaves the
    deck's."""
    warnings: list[str] = []
    colour = "use a six-digit hexadecimal colour such as #111827; this slide takes the deck's"
    if "backgroundColor" in theme:
        warnings.append(
            f"{path}.backgroundColor: a slide's ground is its own backgroundColor, beside its theme, so a "
            "Lamp that doesn't know slide themes draws it too; this one is ignored"
        )
    for key, floor, role in (("foregroundColor", 4.5, "body text"), ("accentColor", 3.0, "accent text")):
        value = theme.get(key)
        if value is None:
            continue
        if not isinstance(value, str) or HEX_COLOR.fullmatch(value) is None:
            warnings.append(f"{path}.{key}: {colour}")
            continue
        ratio = contrast_ratio(value, ground)
        if ratio is not None and ratio < floor:
            warnings.append(
                f"{path}.{key}: {role} contrasts with this slide's background at only {ratio:.1f}:1; "
                f"aim for {floor:.1f}:1 or more"
            )
    for key in ("typeface", "headingTypeface"):
        value = theme.get(key)
        if value is not None and not nonempty(value):
            warnings.append(f"{path}.{key}: a typeface names a font family or system style; this slide takes the deck's")
    highlights = theme.get("highlights")
    if highlights is not None and not isinstance(highlights, dict):
        warnings.append(
            f"{path}.highlights: a slide's highlights are an object of names and colours; "
            "these are read as if absent"
        )
    elif isinstance(highlights, dict):
        for name in sorted(highlights):
            value = highlights[name]
            if not isinstance(value, str):
                warnings.append(f"{path}.highlights.{name}: {colour}")
            elif not name.strip(SWIFT_WHITESPACE):
                warnings.append(f"{path}.highlights: a highlight needs a name for emphasis to give; this one is left out")
            elif HEX_COLOR.fullmatch(value) is None:
                warnings.append(f"{path}.highlights.{name}: {colour}")
            else:
                ratio = contrast_ratio(value, ground)
                if ratio is not None and ratio < 3.0:
                    warnings.append(
                        f"{path}.highlights.{name}: highlighted words contrast with this slide's background "
                        f"at only {ratio:.1f}:1; aim for 3.0:1 or more"
                    )
            # A highlight Lamp reads at all: one whose colour is words.
            if isinstance(value, str) and HEX_COLOR.fullmatch(name):
                warnings.append(f"{path}.highlights.{name}: {HEX_HIGHLIGHT_NAME}")
    warnings.extend(type_value_issues(theme.get("type"), f"{path}.type"))
    return warnings


def slide_highlight_names(slide: dict, deck_names: set[str]) -> set[str]:
    """The highlights a slide's emphasis may name: the deck's, and those its
    own theme gives as colours Lamp draws, as core's `applying` lays them.
    NFC-normalised, since Swift compares names canonically."""
    merged = drawn_theme({"highlights": {name: "#000000" for name in deck_names}}, slide)
    return {unicodedata.normalize("NFC", name) for name in merged.get("highlights", {})}


def drawn_theme(theme: object, slide: dict) -> dict:
    """The deck's theme as `slide` draws it, its own laid over it: mirrors
    core's `LampPresentationTheme.applying`. Colours count only as #RRGGBB,
    typefaces only when they aren't blank, highlights by name, the slide's
    winning (record 0065)."""
    merged = dict(theme) if isinstance(theme, dict) else {}
    own = slide.get("theme")
    if not isinstance(own, dict):
        return merged
    for key in ("foregroundColor", "accentColor"):
        value = own.get(key)
        if isinstance(value, str) and HEX_COLOR.fullmatch(value) is not None:
            merged[key] = value
    for key in ("typeface", "headingTypeface"):
        if nonempty(own.get(key)):
            merged[key] = own[key]
    highlights = own.get("highlights")
    if isinstance(highlights, dict):
        drawn = {
            name: value for name, value in highlights.items()
            # Blank as Swift trims, a zero-width space included.
            if name.strip(SWIFT_WHITESPACE) and isinstance(value, str) and HEX_COLOR.fullmatch(value) is not None
        }
        if drawn:
            # Keyed as Swift keys a dictionary of strings, canonically, so a
            # slide's café replaces the deck's however either is composed.
            def canonical(layer: dict) -> dict:
                return {
                    unicodedata.normalize("NFC", name) if isinstance(name, str) else name: value
                    for name, value in layer.items()
                }
            base = merged.get("highlights")
            merged["highlights"] = {**canonical(base if isinstance(base, dict) else {}), **canonical(drawn)}
    return merged


def layout_groups(layout: str, variant, items: list[tuple[int, str]]) -> list[tuple[list[int], int | None]]:
    """(passages, citation) per group as `layout` reads `items`, each an
    (index, kind) in stored order with any picture behind left out. Mirrors
    core's plan: the blocks a layout takes as prose, closed at each citation."""
    if layout == "two-column":
        return column_attribution(items)
    taken: set[int] = set()

    def first(kinds: set) -> None:
        for index, kind in items:
            if index not in taken and kind in kinds:
                taken.add(index)
                return

    word = variant == "word" and layout in {"title", "closing"}
    if word:
        first({"title"}); first({"subtitle"}); first({"body"})
        prose_kinds = {"scripture", "quotation"}
    elif layout in {"title", "closing"}:
        first({"title"}); first({"subtitle", "body"})
        prose_kinds = {"scripture", "quotation"}
    elif layout == "title-and-body":
        first({"title"})
        prose_kinds = {"subtitle", "body", "scripture", "quotation"}
    elif layout == "blank":
        prose_kinds = {"title", "subtitle", "body", "scripture", "quotation"}
    elif layout in {"scripture", "quotation"}:
        prose_kinds = {"scripture", "quotation", "body"}
    else:
        prose_kinds = set()
    groups: list[tuple[list[int], int | None]] = []
    pending: list[int] = []
    for index, kind in items:
        if index not in taken and kind in prose_kinds:
            pending.append(index)
        elif kind == "citation":
            groups.append((pending, index))
            pending = []
    if pending:
        groups.append((pending, None))
    return groups


def column_attribution(items: list[tuple[int, str]]) -> list[tuple[list[int], int | None]]:
    """Mirrors core's `columnGroups`: each column's passages and their
    citations, the first four columns."""
    return [group for _, groups in column_reading(items) for group in groups]


def column_reading(items: list[tuple[int, str]]) -> list[tuple[int | None, list[tuple[list[int], int | None]]]]:
    """Each of the first four columns' heading, and its passages with their
    citations, as core's `columnGroups` reads them."""
    title_taken = False
    rest = []
    for index, kind in items:
        if kind == "title" and not title_taken:
            title_taken = True
            continue
        rest.append((index, kind))
    uses_headings = any(kind == "subtitle" for _, kind in rest)
    columns: list[tuple[int | None, list[tuple[list[int], int | None]]]] = []
    pending: list[int] = []

    def close(citation) -> None:
        nonlocal pending
        if pending and columns:
            columns[-1][1].append((pending, citation))
            pending = []

    for index, kind in rest:
        if kind == "subtitle":
            close(None)
            columns.append((index, []))
        elif kind in {"body", "scripture", "quotation"}:
            if uses_headings and columns:
                pending.append(index)
            else:
                columns.append((None, [([index], None)]))
        elif kind == "citation":
            if uses_headings:
                close(index)
            elif columns and columns[-1][1] and columns[-1][1][-1][1] is None and columns[-1][1][-1][0]:
                columns[-1][1][-1] = (columns[-1][1][-1][0], index)
    close(None)
    return columns[:4]


def attribution(slide: dict, blocks: list, composed) -> list[tuple[list[int], int | None]]:
    layout, variant, items = layout_reading(slide, blocks, composed)
    return layout_groups(layout, variant, items)


def layout_reading(slide: dict, blocks: list, composed) -> tuple[str, object, list[tuple[int, str]]]:
    """Mirrors core's `LampPresentationSlide.attribution` for an arranged
    slide (record 0070): the stored order, less what the arrangement leaves
    out, a caption in a frame read as words but a held picture's (record
    0080); read as title and body, a heading after the first as a subtitle,
    where the layout would drop framed words."""
    members = {index for _, _, framed in composed["frames"] for index in framed}
    drawn = set(composed["drawn"])
    credits = drawn - members
    order = sorted(drawn)
    kinds = {}
    for index in order:
        kind = blocks[index].get("kind")
        # The caption of a picture a frame holds stays its caption (record
        # 0080), as the credit of the one behind does.
        kept = index in credits or index == composed["picture_caption"]
        kinds[index] = "body" if kind == "caption" and not kept else kind
    layout = slide.get("layout", "")
    variant = slide.get("variant")
    variant = variant if isinstance(variant, str) and VARIANTS.get(variant) is not None and layout in VARIANTS[variant] else None
    reading = [dict(blocks[index], kind=kinds[index]) for index in order]
    background = composed["background"]
    if background is not None and background != DESIGN_STILL:
        reading.insert(sorted(order + [background]).index(background), blocks[background])
    # A blank slide pairs no citation, setting them all at its foot.
    pairs_nothing = layout == "blank" and any(kinds[index] == "citation" for index in order)
    still = design_still(slide)
    if pairs_nothing or any(kind in FRAMED_KINDS for _, kind in undrawn_blocks(layout, reading, variant, still)):
        layout, variant = "title-and-body", None
        titled = False
        for index in order:
            if kinds[index] == "title":
                if titled:
                    kinds[index] = "subtitle"
                titled = True
    return layout, variant, [(index, kinds[index]) for index in order]


def attribution_warnings(slide: dict, blocks: list, composed, path: str) -> list[str]:
    """Mirrors core's `attributionIssues`: where frames contradict the
    stored order's pairing, which a reorder always fixes."""
    warnings: list[str] = []
    layout, variant, items = layout_reading(slide, blocks, composed)
    groups = layout_groups(layout, variant, items)
    columns = column_reading(items) if layout == "two-column" else []
    headed = any(heading is not None for heading, _ in columns)
    if headed:
        closes = (
            "a citation credits the passages before it in its column, back to the previous citation or the "
            "column's heading"
        )
    elif layout == "two-column":
        closes = (
            "on two columns with no headings, a citation credits only the prose block just before it, which "
            "is a column of its own"
        )
    else:
        closes = "a citation credits every passage before it, back to the previous citation"
    inherited = (
        "Name the frame of any block that has none before moving it, since it takes the frame of the block "
        "before it"
    )
    frame_of = {}
    for _, name, framed in composed["frames"]:
        for index in framed:
            frame_of.setdefault(index, name)
    credited = {}
    for passages, citation in groups:
        for index in passages:
            credited.setdefault(index, citation)
    for passages, citation in groups:
        if citation is None:
            continue
        frames: list[str] = []
        for index in passages:
            name = frame_of.get(index)
            if name is not None and name not in frames:
                frames.append(name)
        if len(frames) > 1:
            named = " and ".join(f"'{name}'" for name in frames)
            warnings.append(
                f"{path}.blocks[{citation}]: this citation credits passages in frames {named}, as the "
                f"blocks' order pairs them: {closes}. Reorder the blocks so it directly follows only the "
                "passages it credits; where one source is meant for passages in two frames, repeat the "
                f"citation in each frame, or put the passages in one frame. {inherited}"
            )
    for _, name, framed in composed["frames"]:
        # Each frame walked once, from its end, knowing the next citation.
        following = None
        found: list[int] = []
        for index in reversed(framed):
            if blocks[index].get("kind") == "citation":
                following = index
            elif index in credited and following is not None and credited[index] != following:
                found.append(index)
        for index in reversed(found):
            warnings.append(
                f"{path}.blocks[{index}]: in frame '{name}' this passage is followed by a citation that "
                f"the blocks' order gives to other words ({closes}), so a Lamp that draws the layout "
                f"credits it differently. Reorder the blocks so the passage directly precedes its own "
                f"citation; where its own citation stands in another frame, move that citation into this "
                f"passage's frame. {inherited}"
            )
    # A column runs from its heading to the next in the blocks' order: a
    # passage in a frame with a heading of its own belongs under one of them.
    if headed:
        heading_frames = {frame_of.get(heading) for heading, _ in columns if heading is not None} - {None}
        for heading, column_groups in columns:
            heading_frame = frame_of.get(heading) if heading is not None else None
            column = [index for passages, _ in column_groups for index in passages]
            beside_heading = any(frame_of.get(index) == heading_frame for index in column)
            for passages, _ in column_groups:
                for index in passages:
                    frame = frame_of.get(index)
                    if (
                        frame is not None and heading_frame is not None and frame != heading_frame
                        and (frame in heading_frames or beside_heading)
                    ):
                        warnings.append(
                            f"{path}.blocks[{index}]: this passage falls under another frame's heading: a "
                            "column runs from its heading to the next, in the blocks' order. Put each heading "
                            f"directly before its own passages. {inherited}"
                        )
    return warnings


def moving_file(block: dict):
    """Mirrors core's `movingFile`: the file a picture plays, its clip's
    where that is a file, else its loop's where Lamp plays it; None for
    another kind of block, a loop Lamp won't play, or a streamed clip."""
    if block.get("kind") != "image":
        return None
    clip = block.get("clip")
    if clip is not None:
        origin = clip_origin(clip.get("source")) if isinstance(clip, dict) else None
        return origin[1] if origin and origin[0] == "file" else None
    video = block.get("video")
    return video if isinstance(video, str) and safe_asset_path(video) and video_playable(video) else None


def byte_count(value):
    """A range's bytes as core reads them: a whole number from 0 to what a
    64-bit count holds, a fraction or one past it unreadable; else None."""
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value if 0 <= value <= 2**63 - 1 else None
    if isinstance(value, float) and value.is_integer() and 0 <= value < 2**63:
        return int(value)
    return None


def video_range_greys(value):
    """(low, high) where a range can be judged against, else None."""
    if not isinstance(value, dict):
        return None
    low, high = type_number(value.get("low")), type_number(value.get("high"))
    if low is None or high is None or not (0 <= low <= 1 and 0 <= high <= 1 and low <= high):
        return None
    return low, high


def video_range_issue(block: dict):
    """Mirrors core's `videoRangeIssue`, read without the file."""
    value = block.get("videoRange")
    fallback = "so the words over it are judged against every grey"
    if value is None:
        return None
    if not isinstance(value, dict):
        return f"a videoRange is an object of low, high and bytes; this one isn't, {fallback}"
    if type_number(value.get("low")) is None or type_number(value.get("high")) is None \
            or byte_count(value.get("bytes")) is None:
        return (
            "a videoRange gives its low and high grey, each a number from 0 to 1, and the bytes of the "
            f"file measured; this one lacks one, {fallback}"
        )
    if video_range_greys(value) is None:
        return f"a videoRange's low and high run from 0 to 1, low no higher than high; this one doesn't, {fallback}"
    if moving_file(block) is None:
        return (
            "this block is not a picture playing a file Lamp plays, a loop or a clip in the deck's folder, "
            "so its videoRange is unused. Remove it"
        )
    return None


def wash_issue(block: dict):
    """Mirrors core's `washIssue` (record 0111): a wash that isn't a number,
    a true or false included, one outside 0 to 1, or one on a block that
    isn't the picture behind the slide."""
    if "wash" not in block or block.get("wash") is None:
        return None
    wash = type_number(block.get("wash"))
    if wash is None:
        return "a wash is a number from 0 to 1; this one isn't, so the picture is drawn unwashed"
    if not 0 <= wash <= 1:
        return "a wash runs from 0, none, to 1, the theme's ground alone; this one doesn't, so the picture is drawn unwashed"
    if not is_background(block):
        return "only the picture behind the slide is washed, and this block isn't one, so its wash is unused. Remove it"
    return None


def open_size(deck_directory: Path, relative: str):
    """The size of `relative` in the deck's folder, reached following no
    link, as Lamp reads it; None where it isn't a file there."""
    descriptor = open_in_deck(deck_directory, relative)
    if descriptor is None:
        return None
    try:
        return os.fstat(descriptor).st_size
    finally:
        os.close(descriptor)


def composition_issues(
    slide: dict, composed, path: str, theme: object = None, grounds: object = None, grid_width: float = 1600
) -> tuple[list[str], list[str]]:
    """Mirrors core's `compositionIssues`. Every fault is a warning, since
    Lamp opens the deck and draws what it can: a frame it can't draw is left
    out, and a slide with none is drawn by its layout."""
    errors: list[str] = []
    warnings: list[str] = []
    base = f"{path}.composition"
    named: set[str] = set()
    for index, frame in enumerate(composition_frames(slide)):
        frame_path = f"{base}.frames[{index}]"
        if not isinstance(frame, dict):
            frame = {}
        name = frame_name(frame)
        if name is None:
            warnings.append(f"{frame_path}.name: a frame needs a name, for its blocks to give as their frame")
        elif name in named:
            warnings.append(f"{frame_path}.name: frame name '{name}' is duplicated; the first is drawn")
        else:
            named.add(name)
        for key, is_position in (("x", True), ("y", True), ("width", False), ("height", False)):
            value = frame_number(frame, key)
            fits = value is not None and (0 <= value <= 1 if is_position else 0 < value <= 1)
            if not fits:
                warnings.append(
                    f"{frame_path}.{key}: a frame's x, y, width and height are fractions of the slide "
                    "from 0 to 1, its width and height more than 0"
                )
        if frame_geometry_valid(frame) and not frame_lies_on_slide(frame):
            warnings.append(
                f"{frame_path}: this frame runs off the slide: its x plus its width, and its y plus "
                "its height, are at most 1"
            )
        # A value Lamp can't read is drawn as if absent, as core decodes it.
        size = frame.get("size")
        if size is not None:
            if frame_number(frame, "size") is None:
                warnings.append(
                    f"{frame_path}.size: this frame's size isn't a number Lamp can read; it runs from 14 "
                    "to 160 design units. This frame starts at 48"
                )
            elif not FRAME_SIZES[0] <= size <= FRAME_SIZES[1]:
                drawn = int(min(max(size, FRAME_SIZES[0]), FRAME_SIZES[1]))
                warnings.append(
                    f"{frame_path}.size: a frame's size runs from 14 to 160 design units; "
                    f"this frame starts at {drawn}"
                )
        align = frame.get("align")
        if align is not None:
            if not isinstance(align, str):
                warnings.append(
                    f"{frame_path}.align: this frame's align isn't a word Lamp can read; use leading, "
                    "center or trailing. This frame is aligned leading"
                )
            elif align not in FRAME_ALIGNS:
                warnings.append(
                    f"{frame_path}.align: '{align}' is not an alignment Lamp draws; use leading, center "
                    "or trailing. This frame is aligned leading"
                )
        # Type tokens (record 0066).
        warnings.extend(type_value_issues(frame.get("type"), f"{frame_path}.type"))
        anchor = frame.get("anchor")
        if anchor is not None:
            if not isinstance(anchor, str):
                warnings.append(
                    f"{frame_path}.anchor: this frame's anchor isn't a word Lamp can read; use top, "
                    "middle or bottom. This frame's words start at the top"
                )
            elif anchor not in FRAME_ANCHORS:
                warnings.append(
                    f"{frame_path}.anchor: '{anchor}' is not an anchor Lamp draws; use top, middle or "
                    "bottom. This frame's words start at the top"
                )
        # Frames sized together (record 0142): a name that isn't text draws
        # the frame alone.
        if frame.get("sizeWith") is not None and not isinstance(frame.get("sizeWith"), str):
            warnings.append(
                f"{frame_path}.sizeWith: this frame's sizeWith isn't text Lamp can read; it names the frames this "
                "one is sized with. This frame is sized alone"
            )
        # A chart's frame over a picture stands on a solid plate whatever its
        # form, fit and opacity, which its own warning says (record 0094).
        held = composed["held"] if composed is not None else None
        stands_a_chart = (
            held is not None and held[0] == index and composed["background"] is not None
            and blocks_of(slide)[held[2]].get("kind") == "chart"
        )
        warnings.extend(readability_issues(frame, theme, frame_path, grounds, stands_a_chart))
    # Readability (records 0071 and 0106): a backing is kept within its own
    # frame, but a frame lying over another can still put it under that
    # frame's words. Said here of a frame whose backing always lays a cover;
    # Lamp's automatic cover is laid only where the words need it, which
    # render_deck's drawing says.
    frames = composition_frames(slide)
    drawn = [index for index, _ in drawn_frames(frames)]
    for index in drawn:
        frame = frames[index]
        if not asks_for_cover(frame):
            continue
        other = next((o for o in drawn if o != index and frames_overlap(frame, frames[o])), None)
        if other is not None:
            warnings.append(
                f"{base}.frames[{index}].backing: this frame's backing always lays a cover, which overlaps frame "
                f"'{frame_name(frames[other])}' and can lie under its words; keep a frame with a shade, a plate "
                "or an opacity clear of the others"
            )
    if composed is None:
        warnings.append(
            f"{base}: this composition has no frame Lamp can draw, so the slide is drawn by its layout"
        )
    else:
        held = composed["held"][0] if composed["held"] is not None else None
        for index, _, members in composed["frames"]:
            if not members and index != held:
                warnings.append(f"{base}.frames[{index}]: no block is drawn in this frame")
        # A frame holding a picture or chart sizes its caption alone (record
        # 0142).
        if composed["held"] is not None:
            holder = frames[held] if isinstance(frames[held], dict) else {}
            size_with = holder.get("sizeWith")
            if isinstance(size_with, str) and size_with:
                kind = "chart" if blocks_of(slide)[composed["held"][2]].get("kind") == "chart" else "picture"
                warnings.append(
                    f"{base}.frames[{held}].sizeWith: this frame holds a {kind}, so it is sized alone: only frames "
                    "holding words alone are sized together"
                )
        warnings.extend(held_chart_issues(slide, composed, base, grid_width, theme, grounds))
    return errors, warnings


# The least room a frame holding a chart should give it, as fractions of the
# slide. Mirrors core's `LampPresentationFrame.leastChartSize`.
CHART_LEAST_WIDTH = 0.36
CHART_LEAST_HEIGHT = 574.0 / 900


def held_chart_issues(
    slide: dict, composed: dict, base: str, grid_width: float = 1600, theme: object = None, grounds: object = None
) -> list[str]:
    """Mirrors core's `heldChartIssues` (record 0094): over a picture, the
    backing's form, fit and opacity a held chart's frame names, which its
    plate doesn't read; and a frame smaller than a layout's room for a
    chart."""
    held = composed["held"]
    blocks = slide.get("blocks") if isinstance(slide.get("blocks"), list) else []
    if held is None or blocks[held[2]].get("kind") != "chart":
        return []
    warnings: list[str] = []
    index = held[0]
    frame = composition_frames(slide)[index]
    frame_path = f"{base}.frames[{index}]"
    backing = frame.get("backing")
    # A rule's ring kept on the plate: said where that grows the padding or
    # cuts the radius. Mirrors core's `ruleHeld(by:reach:)`.
    reach = rule_reach(frame)
    if composed["background"] is not None and reach is not None:
        padding, radius = backing_padding(frame), backing_radius(frame)
        held_padding, held_radius = rule_held(frame)
        if held_padding > padding or held_radius < radius:
            warnings.append(
                f"{frame_path}: this frame holds a chart over the picture behind the slide, on a solid plate that "
                "holds its rule and the room the rule is read in, so its padding is drawn at "
                f"{plain_number(held_padding)} design units and its radius at {plain_number(held_radius)}"
            )
    if composed["background"] is not None and isinstance(backing, dict):
        # Given, whether or not Lamp could read what was given.
        named = [key for key in ("form", "fit", "opacity") if backing.get(key) is not None]
        if named:
            listed = named[0] if len(named) == 1 else ", ".join(named[:-1]) + " and " + named[-1]
            warnings.append(
                f"{frame_path}.backing: this frame holds a chart over the picture behind the slide, so it stands "
                f"on a solid plate filling the frame, and its backing's {listed} "
                f"{'is' if len(named) == 1 else 'are'} not read; its padding, radius and color are"
            )
        # The plate's colour, decided as the canvas decides it, with no part
        # for the picture: the frame's plain-ground look on its plate. The
        # colour stands where the frame's ink reads on it at 4.5:1, else
        # where Lamp's does, the slide's own words' colour before the deck's
        # better; else the plate is the first of the drawn background and
        # foreground Lamp's ink reads best on. Mirrors core's
        # `heldChartLook(in:over:)`, text colours only.
        grounds = theme if grounds is None else grounds
        color = frame_color(theme, backing.get("color"))
        if isinstance(color, str) and HEX_COLOR.fullmatch(color) and isinstance(grounds, dict) and isinstance(theme, dict):
            own = slide.get("theme").get("foregroundColor") if isinstance(slide.get("theme"), dict) else None

            def ratio(ink: object, on: str) -> float:
                found = contrast_ratio(ink, on) if isinstance(ink, str) and HEX_COLOR.fullmatch(ink) else None
                return found if found is not None else 0

            def lamp(on: str) -> float:
                if ratio(own, on) >= 4.5:
                    return ratio(own, on)
                return max(ratio(grounds.get("foregroundColor"), on), ratio(grounds.get("backgroundColor"), on))

            if ratio(frame_color(theme, frame.get("ink")), color) < 4.5 and lamp(color) < 4.5:
                choices = [value for value in (theme.get("backgroundColor"), theme.get("foregroundColor")) if isinstance(value, str)]
                plate = max(choices, key=lamp) if choices else None
                if plate is not None and plate.upper() != color.upper():
                    warnings.append(
                        f"{frame_path}.backing.color: neither this frame's ink, the slide's nor the theme's reads at "
                        f"4.5:1 on this frame's backing color {color}, so the chart it holds stands on {plate} instead"
                    )
    # The room inside its padding, as the frame is drawn: on a plate over a
    # picture, else as written, on the deck's own grid, as the canvas lays
    # it out. Mirrors core's `gridWidth(of:)`.
    width, height = frame_number(frame, "width") or 0, frame_number(frame, "height") or 0
    inset = words_inset(frame, grid_width, plate=composed["background"] is not None)
    if width * grid_width - 2 * inset < CHART_LEAST_WIDTH * grid_width or height * 900 - 2 * inset < CHART_LEAST_HEIGHT * 900:
        warnings.append(
            f"{frame_path}: this frame holds a chart, whose type is set for the room a layout gives one, so its "
            "labels can crowd or be cut where the frame, inside its backing's padding, is narrower than "
            f"{plain_number(CHART_LEAST_WIDTH)} of the slide or lower than {plain_number(round(CHART_LEAST_HEIGHT, 2))} of it. "
            "Make the frame at least that size, with its padding"
        )
    return warnings


def backing_padding(frame: dict) -> float:
    """A frame's backing's padding as drawn. Mirrors core's `drawnPadding`."""
    backing = frame.get("backing") if isinstance(frame.get("backing"), dict) else None
    padding = frame_number(backing, "padding") if backing else None
    return 24 if padding is None else min(max(padding, BACKING_PADDINGS[0]), BACKING_PADDINGS[1])


def backing_radius(frame: dict) -> float:
    """A frame's backing's radius as a plate draws it, within its padding."""
    backing = frame.get("backing") if isinstance(frame.get("backing"), dict) else None
    radius = frame_number(backing, "radius") if backing else None
    radius = 0 if radius is None else min(max(radius, BACKING_RADII[0]), BACKING_RADII[1])
    return min(radius, backing_padding(frame))


def rule_held(frame: dict) -> tuple[float, float]:
    """The padding and radius of the plate a held chart stands on over a
    picture: with a rule, the padding at least its reach and the radius no
    more than the padding leaves past it. Mirrors core's
    `ruleHeld(by:reach:)` as `standingAChart` uses it."""
    padding, radius = backing_padding(frame), backing_radius(frame)
    reach = rule_reach(frame)
    if reach is None:
        return padding, radius
    grown = max(padding, reach)
    return grown, max(min(radius, grown - reach), 0)


def words_inset(frame: dict, grid_width: float, plate: bool = False) -> float:
    """How far a frame's words stand in from its edges on a grid
    `grid_width` wide: a shade's or a plate's padding, held to what leaves
    them a unit of room. Mirrors core's `wordsInset(onGrid:)`, with `plate`
    reading the frame as `standingAChart` draws it, its padding grown to
    hold its rule."""
    backing = frame.get("backing") if isinstance(frame.get("backing"), dict) else None
    form = "plate" if plate else (backing.get("form") if backing and backing.get("form") in BACKING_FORMS else "auto")
    if form == "auto":
        return 0
    padding = rule_held(frame)[0] if plate else backing_padding(frame)
    across = (frame_number(frame, "width") or 0) * grid_width
    down = (frame_number(frame, "height") or 0) * 900
    return max(0, min(padding, (across - 1) / 2, (down - 1) / 2))


def is_background(block: object) -> bool:
    return (
        isinstance(block, dict)
        and block.get("kind") == "image"
        and block.get("placement") == "background"
    )


# The picture behind a slide that draws a design and no block names its
# still: drawn, but no block's index.
DESIGN_STILL = -1


def design_still(slide: object):
    """The still a slide's design draws, where its path is safe; else None.
    Mirrors core's `LampPresentationSlideDesign.drawnStill` (record 0127)."""
    design = slide.get("design") if isinstance(slide, dict) else None
    if not isinstance(design, dict):
        return None
    still = design.get("still")
    return still if isinstance(still, str) and safe_asset_path(still) else None


def names_still(block: object, still) -> bool:
    """Whether `block` is a background block naming a design's `still`:
    drawn as the still, reading none of the block's own picture fields.
    Compared composed (NFC), as Swift compares strings, so an accented name
    spelled two ways is one still (Codex, round 3 on the Mac's item 8); the
    paths themselves are left as written, for finding the file."""
    if still is None or not is_background(block):
        return False
    path = block.get("assetPath")
    return isinstance(path, str) and isinstance(still, str) and (
        unicodedata.normalize("NFC", path) == unicodedata.normalize("NFC", still)
    )


def background_index(blocks: list, still=None):
    """The picture behind the slide, as core's `plan` takes it: with a
    design's still, the first background block naming it, or `DESIGN_STILL`
    where none does (record 0127); else the first background block."""
    if still is not None:
        return next((index for index, block in enumerate(blocks) if names_still(block, still)), DESIGN_STILL)
    return next((index for index, block in enumerate(blocks) if is_background(block)), None)


DESIGN_FIELDS = (
    ("page", "a design's page is a file in the workspace's Assets, such as Assets/steps.html; this one isn't, so "
     "it is left out"),
    ("still", "a design's still is a file in Assets, such as Assets/steps-3f9a.png; this one isn't, so the slide "
     "is drawn as if it had no design"),
    ("settings", "a design's settings are an object of names; these aren't, so they are left out"),
    ("drawn", "a design's drawn is an object of with and frames; this one isn't, so it is left out"),
    ("drawn.with", "drawn.with is the fingerprint render_design gave, as text; this one isn't, so it is left out"),
    ("drawn.frames", "drawn.frames is a list of frames; this one isn't, so it is left out"),
)
DESIGN_LONGEST_TEXT = 200


def design_unreadable(design: dict) -> set:
    """The fields of `design` Lamp can't read, by their path, as core reads
    them leniently (`LampPresentationSlideDesign`): a page or still that
    isn't a safe asset path, settings that aren't an object or a setting
    that isn't true or false, a finite number or text of at most 200
    characters, and a drawn, its with or its frames of the wrong shape."""
    unreadable = set()
    for field in ("page", "still"):
        value = design.get(field)
        if value is not None and not (isinstance(value, str) and safe_asset_path(value)):
            unreadable.add(field)
    settings = design.get("settings")
    if settings is not None:
        if not isinstance(settings, dict):
            unreadable.add("settings")
        else:
            for name, value in settings.items():
                readable = (
                    isinstance(value, bool)
                    or (isinstance(value, (int, float)) and not isinstance(value, bool) and finite_number(value))
                    or (isinstance(value, str) and grapheme_count(value) <= DESIGN_LONGEST_TEXT)
                )
                if not readable:
                    unreadable.add(f"settings.{name}")
    drawn = design.get("drawn")
    if drawn is not None:
        if not isinstance(drawn, dict):
            unreadable.add("drawn")
        else:
            if drawn.get("with") is not None and not isinstance(drawn.get("with"), str):
                unreadable.add("drawn.with")
            if drawn.get("frames") is not None and not isinstance(drawn.get("frames"), list):
                unreadable.add("drawn.frames")
    return unreadable


def design_warnings(slide: dict, blocks: list, composed, path: str) -> list[str]:
    """A slide's design's warnings, each where core's validator gives it
    (`designIssues`, record 0127): one that isn't an object, a field Lamp
    can't read, a design naming no still, a drawn design with no page or
    no drawn.with (record 0140), and, where the page drew frames,
    a background block naming its still and a slide with no composition
    to set its words in."""
    design = slide.get("design")
    if design is None:
        return []
    if not isinstance(design, dict):
        return [
            f"{path}.design: a slide's design is an object of its page, settings, still and what drew it; this "
            "one isn't, so the slide is drawn without it"
        ]
    warnings = []
    unreadable = design_unreadable(design)
    for field, message in DESIGN_FIELDS:
        if field in unreadable:
            warnings.append(f"{path}.design.{field}: {message}")
    for field in sorted(field for field in unreadable if field.startswith("settings.")):
        warnings.append(
            f"{path}.design.{field}: a setting is true or false, a number, or text of at most "
            f"{DESIGN_LONGEST_TEXT} characters; this one isn't, so it is left out"
        )
    if design.get("still") is None:
        warnings.append(
            f"{path}.design.still: this design names no still, so the slide is drawn as if it had no design. "
            "Give it the still render_design wrote"
        )
    # A drawn design with no page, or no fingerprint of what drew it, is
    # drawn as stored and never checked: render_deck can't say when it is
    # stale, and Studio can't draw it again (record 0140).
    # A still Lamp can draw: one it can't is warned of above, and the slide
    # drawn as if it had no design (Codex, on item 10's ninth commit).
    if design_still(slide) is not None:
        if design.get("page") is None and "page" not in unreadable:
            warnings.append(
                f"{path}.design.page: this design names no page, so it is drawn as stored and never checked "
                "against what drew it. Paste the use render_design gave, page and all"
            )
        drawn = design.get("drawn")
        drawn_with = drawn.get("with") if isinstance(drawn, dict) else None
        if drawn_with is None and "drawn" not in unreadable and "drawn.with" not in unreadable:
            warnings.append(
                f"{path}.design.drawn.with: this design has no drawn.with, the fingerprint of what drew it, so "
                "it is never checked for staleness. Paste the use render_design gave, drawn and all"
            )
    still = design_still(slide)
    # Sync carries only files directly in Assets: a still deeper down draws
    # here and is missing on every other device (Codex, round 6 on item 8).
    if still is not None and not travels_with_its_deck(still):
        warnings.append(
            f"{path}.design.still: this still isn't directly in Assets, so it doesn't sync: other devices "
            "draw the slide as if it had no design. Keep it as render_design writes it, such as "
            "Assets/steps-3f9a.png"
        )
    drawn = design.get("drawn")
    frames = drawn.get("frames") if isinstance(drawn, dict) else None
    if still is None or not isinstance(frames, list) or not frames:
        return warnings
    for index, block in enumerate(blocks):
        if names_still(block, still):
            warnings.append(
                f"{path}.blocks[{index}]: this picture is the design's still, and the design drew frames: a Lamp "
                "that doesn't know designs draws it behind the layout's words, across cards drawn for the "
                "frames. Leave it out; the design draws the still"
            )
    if composed is None:
        warnings.append(
            f"{path}.design: this design drew frames for words, but the slide has no composition to set them "
            "in: the layout's words lie across what was drawn for the frames. Give the slide the composition "
            "render_design returned"
        )
    return warnings


def undrawn_blocks(layout: str, blocks: list, variant: object = None, still=None) -> list[tuple[int, str]]:
    """Indexes and kinds of blocks this layout will not draw.

    A picture behind the slide is taken first, on every layout, and the rest
    is read as if it were not there: a design's `still` where it draws one
    (record 0127), else the first background block. Another one is not
    drawn. Where the layout draws no picture or chart beside the prose, the
    first caption credits the one behind: one the layout leaves out, as a
    title slide does, is no picture beside it (Codex, round 3 on the Mac's
    item 8).
    """
    background = background_index(blocks, still)
    backgrounds = [index for index, block in enumerate(blocks) if is_background(block)]
    rest = [None if is_background(block) else block for block in blocks]
    undrawn_backgrounds = [(index, "image") for index in backgrounds if index != background]
    left_out = {index for index, _ in undrawn_in_layout(layout, rest, variant)}
    if background is not None and not any(
        isinstance(b, dict) and b.get("kind") in ("image", "chart") and index not in left_out
        for index, b in enumerate(rest)
    ):
        credit = next(
            (i for i, b in enumerate(rest) if isinstance(b, dict) and b.get("kind") == "caption"),
            None,
        )
        if credit is not None:
            rest[credit] = None
    return sorted(set(undrawn_backgrounds + undrawn_in_layout(layout, rest, variant)))


def undrawn_in_layout(layout: str, blocks: list, variant: object = None) -> list[tuple[int, str]]:
    if layout == "two-column":
        return undrawn_in_columns(blocks)
    capacity = LAYOUT_CAPACITY.get(layout)
    if capacity is None:
        return []
    used: dict[str, int] = {}
    subtitle_slot_taken = False
    picture_slot_taken = False
    undrawn: list[tuple[int, str]] = []
    for index, block in enumerate(blocks):
        if not isinstance(block, dict):
            continue
        kind = block.get("kind")
        if kind not in capacity:
            undrawn.append((index, str(kind)))
            continue
        # A word slide draws its transliteration (subtitle) and its gloss
        # (body) each in a place of its own, as Lamp's plan does.
        if layout in SHARED_SUBTITLE_SLOT and kind in {"subtitle", "body"} and variant != "word":
            if subtitle_slot_taken:
                undrawn.append((index, str(kind)))
            subtitle_slot_taken = True
            continue
        # One picture or one chart, not one of each: counting them separately
        # would approve a slide the renderer draws with the chart missing.
        if kind in SHARED_PICTURE_SLOT:
            if picture_slot_taken:
                undrawn.append((index, str(kind)))
            picture_slot_taken = True
            continue
        limit = capacity[kind]
        if limit is None:
            continue
        used[kind] = used.get(kind, 0) + 1
        if used[kind] > limit:
            undrawn.append((index, str(kind)))
    # A caption belongs to a picture or a chart; without either it is never
    # drawn. A chart is captioned the same way, which is where the translation
    # a chart counted gets named.
    if layout != "image" and not any(
        isinstance(b, dict) and b.get("kind") in SHARED_PICTURE_SLOT for b in blocks
    ):
        for index, block in enumerate(blocks):
            if isinstance(block, dict) and block.get("kind") == "caption":
                if (index, "caption") not in undrawn:
                    undrawn.append((index, "caption"))
    return sorted(set(undrawn))


def clip_origin(source):
    """Where a clip plays from, as core's `LampPresentationClip.origin(of:)`
    reads it: ("file", path), ("youtube", id), ("vimeo", id), or None."""
    text = source.strip(SWIFT_WHITESPACE) if isinstance(source, str) else ""
    if not text:
        return None
    try:
        parts = urlsplit(text)
    except ValueError:
        parts = None
    if not parts or parts.scheme.lower() not in ("http", "https") or not parts.hostname:
        return ("file", text) if safe_asset_path(text) and video_playable(text) else None
    host = parts.hostname.lower()
    if host.startswith("www."):
        host = host[4:]
    path = [part for part in parts.path.split("/") if part]
    query = parse_qs(parts.query)

    def youtube(video):
        if video and len(video) == 11 and all(c.isalnum() and c.isascii() or c in "-_" for c in video):
            return ("youtube", video)
        return None

    if host in ("youtube.com", "m.youtube.com", "music.youtube.com", "youtube-nocookie.com"):
        if not path or path[0] == "watch":
            return youtube((query.get("v") or [None])[0])
        if path[0] in ("embed", "shorts", "live", "v") and len(path) >= 2:
            return youtube(path[1])
        return None
    if host == "youtu.be":
        return youtube(path[0] if path else None)
    if host in ("vimeo.com", "player.vimeo.com"):
        numbers = [part for part in path if part.isdigit() and part.isascii()]
        return ("vimeo", numbers[-1]) if numbers else None
    return None


def clip_warnings_and_errors(clip, kind, has_video, block_path):
    """Mirrors core's `clipIssues`."""
    errors, warnings = [], []
    if not isinstance(clip, dict):
        return [f"{block_path}.clip: expected an object with a source"], []
    source = clip.get("source")
    text = source.strip(SWIFT_WHITESPACE) if isinstance(source, str) else ""
    if not text:
        errors.append(f"{block_path}.clip: a clip needs a source: a file such as Assets/clip.mp4, or a YouTube or Vimeo address")
    elif clip_origin(text) is None:
        if "://" not in text and not safe_asset_path(text):
            errors.append(f"{block_path}.clip: use a relative path inside the presentation folder, such as Assets/clip.mp4")
        else:
            warnings.append(
                f"{block_path}.clip: Lamp plays clips from .mp4, .mov and .m4v files in the deck, and from YouTube "
                "and Vimeo; this picture is shown still"
            )

    def seconds(name):
        value = clip.get(name)
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            return None
        # A number too large for a double is one Lamp cannot read either, and
        # reads as absent.
        try:
            number = float(value)
        except OverflowError:
            return None
        return number if math.isfinite(number) else None

    start, end = seconds("start"), seconds("end")
    if start is not None and not (math.isfinite(start) and start >= 0):
        errors.append(f"{block_path}.clip: a clip's start is seconds from its beginning, 0 or more")
    if end is not None and not (math.isfinite(end) and end > 0):
        errors.append(f"{block_path}.clip: a clip's end is seconds from its beginning, more than 0")
    if start is not None and end is not None and math.isfinite(start) and math.isfinite(end) and end <= start:
        errors.append(f"{block_path}.clip: a clip's end must come after its start")
    starts = clip.get("starts")
    if isinstance(starts, str) and starts not in ("click", "arrival"):
        warnings.append(f"{block_path}.clip: Lamp starts a clip on click or on arrival; '{starts}' is read as click")
    if kind != "image":
        warnings.append(f"{block_path}.clip: only a picture can carry a clip; this one is not played")
    elif has_video:
        warnings.append(f"{block_path}.clip: a picture with a clip plays the clip, not its looping video")
    return errors, warnings


def video_playable(path):
    """Whether Lamp plays the video at `path`, by extension, as core's
    `LampPresentationVideo.isPlayable` judges it."""
    name = path.split("/")[-1]
    dot = name.rfind(".")
    if dot <= 0:
        return False
    return name[dot + 1:].lower() in VIDEO_EXTENSIONS


# A deck carries a moving background to 100 MB and a clip to 250 MB
# (LampPresentationVideo / LampPresentationClip.largestFileBytes).
LOOP_LIMIT = 100_000_000
CLIP_LIMIT = 250_000_000
# Codecs every iPhone and iPad plays, by sample entry: H.264, HEVC, and HEVC
# with Dolby Vision (LampPresentationVideo.everyDevicePlays).
EVERY_DEVICE_PLAYS = {"avc1", "avc3", "hvc1", "hev1", "dvh1", "dvhe"}
CODEC_NAMES = {
    "av01": "AV1", "vp09": "VP9", "vp08": "VP8",
    "apcn": "ProRes", "apch": "ProRes", "apcs": "ProRes", "apco": "ProRes", "ap4h": "ProRes", "ap4x": "ProRes",
    "jpeg": "Motion JPEG", "mjpa": "Motion JPEG", "mjpb": "Motion JPEG", "mp4v": "MPEG-4",
}


def open_in_deck(deck_directory: Path, relative: str) -> int | None:
    """An open descriptor for the regular file at `relative` inside the deck's
    folder, reached one part at a time following no link, as Lamp's own
    workspace walk reaches it; None where that can't be done."""
    parts = relative.split("/")
    if not parts or any(part in ("", ".", "..") for part in parts) or "\0" in relative:
        return None
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0)
    try:
        current = os.open(deck_directory, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
    except (OSError, UnicodeError, ValueError):
        return None
    try:
        for part in parts[:-1]:
            following = os.open(part, flags | getattr(os, "O_DIRECTORY", 0), dir_fd=current)
            os.close(current)
            current = following
        file = os.open(parts[-1], flags | getattr(os, "O_NONBLOCK", 0), dir_fd=current)
    except (OSError, UnicodeError, ValueError):
        # Not there, a link, or a name the file system can't hold.
        os.close(current)
        return None
    os.close(current)
    if not stat.S_ISREG(os.fstat(file).st_mode):
        os.close(file)
        return None
    return file


def codec_name(code: str) -> str:
    """A codec's name as a person would know it, as Lamp names it."""
    if code.startswith(("avc1:", "avc3:")):
        return {"110": "H.264 High 10", "122": "H.264 4:2:2"}.get(code[5:], "H.264 4:4:4")
    return CODEC_NAMES.get(code, f"'{code}'")


def video_codec(handle) -> str | None:
    """The codec of the first enabled video track (moov/trak/mdia/minf/stbl/
    stsd, the track found by its handler, vide, and on by its header's
    flag): of its entries, the first not every device plays, else the first;
    H.264 in High 10, 4:2:2 or 4:4:4 by its avcC profile as avc1:<profile>.
    As LampPresentationVideoFacts reads it. None for a file that is not a
    movie, has no such track, or whose boxes don't hold together. Reads by
    seeking; every size is checked against what is left."""
    def read(offset: int, count: int) -> bytes | None:
        handle.seek(offset)
        data = handle.read(count)
        return data if len(data) == count else None

    def inside(box, skip: int, count: int) -> bytes | None:
        _, body, end = box
        if end - body < skip + count:
            return None
        return read(body + skip, count)

    def boxes(start: int, end: int, until: str | None = None):
        found = []
        offset = start
        while end - offset >= 8 and len(found) < 4096:
            header = read(offset, 8)
            if header is None:
                break
            left = end - offset
            size = int.from_bytes(header[0:4], "big")
            kind = header[4:8].decode("utf-8", "replace")
            header_length = 8
            if size == 1:
                large = read(offset + 8, 8) if left >= 16 else None
                if large is None:
                    break
                size = int.from_bytes(large, "big")
                header_length = 16
            elif size == 0:
                size = left
            if size < header_length or size > left:
                break
            found.append((kind, offset + header_length, offset + size))
            if kind == until:
                break
            offset += size
        return found

    def child(kind: str, box):
        return next((found for found in boxes(box[1], box[2], until=kind) if found[0] == kind), None)

    def entry_codes(descriptions) -> list[str]:
        count = inside(descriptions, 4, 4)
        if count is None:
            return []
        codes = []
        offset = descriptions[1] + 8
        end = descriptions[2]
        for _ in range(min(int.from_bytes(count, "big"), 64)):
            header = read(offset, 8) if end - offset >= 8 else None
            if header is None:
                break
            size = int.from_bytes(header[0:4], "big")
            if size < 8 or size > end - offset:
                break
            code = header[4:8].decode("utf-8", "replace")
            if code in ("avc1", "avc3") and size > 86:
                configuration = next(
                    (box for box in boxes(offset + 86, offset + size, until="avcC") if box[0] == "avcC"), None
                )
                profile = configuration and inside(configuration, 1, 1)
                if profile and profile[0] in (110, 122, 244, 44):
                    code += f":{profile[0]}"
            codes.append(code)
            offset += size
        return codes

    length = handle.seek(0, 2)
    movie = next((box for box in boxes(0, length, until="moov") if box[0] == "moov"), None)
    if movie is None:
        return None
    for track in boxes(movie[1], movie[2]):
        if track[0] != "trak":
            continue
        header = child("tkhd", track)
        flags = header and inside(header, 0, 4)
        if not flags or flags[3] & 1 == 0:
            continue
        media = child("mdia", track)
        handler = media and child("hdlr", media)
        kind = handler and inside(handler, 8, 4)
        if not kind or kind.decode("utf-8", "replace") != "vide":
            continue
        information = child("minf", media)
        table = information and child("stbl", information)
        descriptions = table and child("stsd", table)
        codes = entry_codes(descriptions) if descriptions else []
        if codes:
            return next((code for code in codes if code not in EVERY_DEVICE_PLAYS), codes[0])
    return None


def video_advice(path: str, deck_directory: Path, limit: int, use: str) -> list[str]:
    """What a named video's size and codec mean for a deck, pointing to
    prepare_video; the same sentences as Lamp's own validator. Nothing where
    the file can't be reached as Lamp reaches it, or can't be read."""
    file = open_in_deck(deck_directory, path)
    if file is None:
        return []
    try:
        with os.fdopen(file, "rb") as handle:
            size = os.fstat(handle.fileno()).st_size
            codec = video_codec(handle)
    except OSError:
        return []
    advice = []
    if size > limit:
        advice.append(
            f"'{path}' is {(size + 999_999) // 1_000_000} MB, over the {limit // 1_000_000} MB a deck carries "
            f"for {use}. Bring it in with prepare_video, which makes it smaller; if it is still over, shorten it."
        )
    if codec is not None and codec not in EVERY_DEVICE_PLAYS:
        name = codec_name(codec)
        advice.append(
            f"'{path}' is {name} video, which an iPhone or iPad may not play. "
            "Bring it in with prepare_video, which saves it as HEVC."
        )
    return advice


def still_opens(deck_directory: Path, relative: str) -> bool:
    """Whether a design's still opens as Lamp's workspace walk opens it:
    a plain file reached one part at a time, following no link. A still
    that is a link, or under one, is missing to the preview, which then
    draws the theme's ground, so it is missing here too (Codex, round 5 on
    item 8)."""
    descriptor = open_in_deck(deck_directory, relative)
    if descriptor is None:
        return False
    os.close(descriptor)
    return True


def file_is_there(path: Path) -> bool:
    """Whether `path` is a file beside the deck. One that can't be asked
    of, such as a name longer than the file system takes, isn't there, and
    is said to be missing rather than stopping the check (Codex, round 3 on
    item 8)."""
    try:
        return path.is_file()
    except (OSError, ValueError):
        return False


def travels_with_its_deck(path: str) -> bool:
    """Whether an asset path is one sync carries: a file directly in Assets,
    as every picture Lamp writes is (Codex, round 6 on item 8)."""
    parts = path.split("/")
    return len(parts) == 2 and parts[0] == "Assets" and parts[1] != ""


def safe_asset_path(value):
    """Mirror Lamp's own check: a relative path that cannot leave the folder.

    A deck travels between machines, so an absolute path, a `..` component, or a
    hidden or Windows-style path names a file the library does not own and is
    refused on import.
    """
    if not isinstance(value, str):
        return False
    value = value.strip(SWIFT_WHITESPACE)
    # Swift's limit counts characters, which are never more than code points.
    if not value or (len(value) > 1024 and grapheme_count(value) > 1024):
        return False
    if value[0] in ("/", "~", "\\"):
        return False
    if "\\" in value or ":" in value or "\0" in value:
        return False
    # As Lamp: each of `/ \ : ~ .` a whole character, with no mark on it and
    # nothing joined to it, and no mark first. Lamp reads path syntax by
    # characters and walks the path by code points, and refuses a path where
    # the two would part, as `Assets\u0600/..` does: one part to Lamp, `..`
    # to the walk.
    if extends_grapheme(value[0]):
        return False
    if any(ch in "/\\:~." and not stands_alone(value, index) for index, ch in enumerate(value)):
        return False
    parts = value.split("/")
    return all(part and part not in (".", "..") and not part.startswith(".") for part in parts)


def ignored_hint(layout: str, kind: str) -> str:
    """Why this layout will not draw this kind, in Lamp's own words.

    Mirrors `ignoredHint` in `LampPresentationDeckValidator`. An agent reads
    this script's message and the app shows Swift's, so two phrasings of one
    problem read as two problems — which is why these are kept identical
    rather than merely equivalent.
    """
    if layout in {"title", "closing"}:
        return " beyond its heading and one line beneath it"
    if layout == "two-column":
        if kind in {"body", "subtitle", "scripture", "quotation"}:
            return " beyond its first four columns"
        if kind == "citation":
            return " unless it directly follows the column it attributes"
        if kind in SHARED_PICTURE_SLOT:
            return " — two-column slides draw no picture or chart"
    if kind == "caption":
        return " without an image or chart to caption"
    if kind in SHARED_PICTURE_SLOT:
        return " — a slide draws one picture or chart"
    return ""


def grammar_feature(name: object) -> str | None:
    """The feature `name` reads as, or None. Mirrors `LampGrammarFeature.named`."""
    if not isinstance(name, str):
        return None
    if name in CHART_GRAMMAR_FEATURES:
        return name
    folded = "".join(c for c in name.lower() if c.isalpha())
    for raw, title in CHART_GRAMMAR_FEATURES.items():
        if raw.lower() == folded or "".join(c for c in title.lower() if c.isalpha()) == folded:
            return raw
    return None


def strongs_key_is_prefixed(key: str) -> bool:
    """Whether a Strong's key begins with H or G as Lamp reads it: trimmed,
    uppercased, and its first character whole, so a G with a mark or a
    spacing vowel sign on it is not a G. Mirrors
    `LampStrongsKeyShape.normalized` and the chart check's `key.first`."""
    key = key.strip(SWIFT_WHITESPACE).upper()
    return key[:1] in {"H", "G"} and stands_alone(key, 0)


def chart_issues(block: dict) -> tuple[list[str], list[str]]:
    """Errors and warnings for a chart block, by path within the block.

    Structure only. What a chart is *worth* — whether the key occurs where the
    values say it does — needs the library, so Lamp works the values out and
    this script never second-guesses them. Hence "no values yet" is a warning:
    an agent is meant to write the source and let Lamp fill the rest. The
    rules mirror `LampPresentationDeckValidator` in LampCore.
    """
    kind = block.get("kind")
    chart = block.get("chart")
    if kind != "chart":
        if chart is None:
            return [], []
        return [f"chart: chart data requires chart content, not {kind}"], []
    if chart is None:
        return ["chart: a chart block needs a chart to draw"], []
    if not isinstance(chart, dict):
        return ["chart: expected an object"], []

    errors: list[str] = []
    warnings: list[str] = []
    grouping = chart.get("by")
    if grouping not in CHART_GROUPINGS:
        errors.append(
            "chart.by: expected " + ", ".join(sorted(CHART_GROUPINGS))
        )
    measure = chart.get("measure")
    if measure is not None and measure not in CHART_MEASURES:
        errors.append("chart.measure: expected " + " or ".join(sorted(CHART_MEASURES)))

    # An unknown style is a warning, not an error: Lamp decodes it tolerantly
    # as bars so that a deck written by a newer Lamp still opens on an older
    # one. Saying nothing would leave a typo silently drawn as the wrong chart.
    style = chart.get("style")
    if style is not None and style not in CHART_STYLES:
        warnings.append(
            f"chart.style: {style!r} is not a chart Lamp knows, so it draws as bars. "
            "Expected " + ", ".join(sorted(CHART_STYLES))
        )
    drawn = style if style in CHART_STYLES else "bars"

    feature = None
    if "feature" in chart and chart.get("feature") is not None:
        feature = grammar_feature(chart.get("feature"))
        if feature is None:
            errors.append(
                "chart.feature: expected one of " + ", ".join(CHART_GRAMMAR_FEATURES)
            )

    source = chart.get("source")
    if not isinstance(source, dict):
        errors.append("chart.source: expected an object naming a key and a translation")
    else:
        strongs = source.get("strongs")
        if not nonempty(strongs):
            errors.append("chart.source.strongs: a Strong's key is required")
        elif not strongs_key_is_prefixed(strongs):
            warnings.append(
                "chart.source.strongs: a key usually begins with H or G, as in G26; "
                f"{strongs.strip(SWIFT_WHITESPACE)!r} may not match any tag"
            )
        # A chart by translation compares `translations` and never reads this,
        # but the field itself is still expected, as an empty string.
        if not isinstance(source.get("translationID"), str):
            errors.append("chart.source.translationID: a translation ID is required")
        elif grouping != "translation" and not nonempty(source.get("translationID")):
            errors.append("chart.source.translationID: a translation ID is required")
        if "range" in source and source.get("range") is not None:
            # Only that it is a range at all. Reading it needs Lamp's own
            # reference parser, and guessing here would reject what Lamp takes.
            if not nonempty(source.get("range")):
                errors.append(
                    "chart.source.range: expected whole books, such as NT, "
                    "Romans or Matthew-John"
                )

        translations = source.get("translations")
        if translations is not None:
            if not isinstance(translations, list) or not all(
                isinstance(t, str) for t in translations
            ):
                errors.append("chart.source.translations: expected an array of translation IDs")
            elif grouping == "translation" and not any(nonempty(t) for t in translations):
                errors.append(
                    "chart.source.translations: Name the translations to compare, or leave "
                    "the list out to compare every tagged one."
                )
            if grouping in CHART_GROUPINGS and grouping != "translation":
                warnings.append(
                    "chart.source.translations: Only a chart by translation compares "
                    "translations; this one counts translationID."
                )

        # A chart by translation leaves the Hebrew and Greek texts out unless
        # this says otherwise; anywhere else it means nothing.
        included = source.get("includesOriginalLanguages")
        if included is not None and not isinstance(included, bool):
            # Lamp's decoder refuses a deck over this, so reporting it as a
            # warning would send an agent away with a deck that will not open.
            errors.append("chart.source.includesOriginalLanguages: expected true or false")
        if included is True:
            if grouping in CHART_GROUPINGS and grouping != "translation":
                warnings.append(
                    "chart.source.includesOriginalLanguages: Only a chart by translation "
                    "can hold the Hebrew and Greek texts back, or let them in."
                )

        filter_ = source.get("filter")
        if filter_ is not None:
            filter_errors, filter_warnings = chart_filter_issues(filter_, grouping, feature)
            errors.extend(filter_errors)
            warnings.extend(filter_warnings)

    if grouping == "grammar" and chart.get("feature") is None:
        errors.append(
            "chart.feature: A chart by grammar names its feature, such as "
            "grammaticalCase or tense."
        )
    if chart.get("feature") is not None and grouping in CHART_GROUPINGS and grouping != "grammar":
        warnings.append("chart.feature: A feature is read only by a chart by grammar.")

    if drawn == "grid" and grouping in CHART_GROUPINGS and grouping != "book":
        errors.append("chart.by: A grid shades each book's chapters, so it charts by book.")
    if drawn == "card" and grouping in CHART_GROUPINGS and grouping != "book":
        errors.append(
            "chart.by: A card draws a column for each book under the word, so it charts by book."
        )
    if drawn == "share" and grouping in CHART_NOT_PART_OF_WHOLE:
        errors.append(
            "chart.style: "
            + (
                "Each translation counts the whole again, so they are not slices of one ring."
                if grouping == "translation"
                else "Companions are measured against chance, not counted, so they make no ring."
            )
        )
    if measure == "verses" and grouping not in GROUPINGS_COUNTING_VERSES:
        errors.append(
            "chart.measure: Only a chart by book, section or translation can count "
            "verses; other groupings count occurrences."
        )
    if measure == "verses" and drawn == "grid":
        errors.append(
            "chart.measure: A grid shades chapters, which hold no verse count; count "
            "occurrences or draw it as bars."
        )
    if drawn == "share" and measure == "perThousandWords":
        warnings.append(
            "chart.measure: A share is of occurrences: rates per thousand words do "
            "not add up to a whole, so the ring counts occurrences."
        )
    if grouping == "companion" and measure == "perThousandWords":
        warnings.append(
            "chart.measure: A companion is measured by how many times chance it shares "
            "the key's verses, so the measure is not read."
        )

    sources = chart.get("sources")
    if sources is not None and not (
        isinstance(sources, list) and all(isinstance(s, str) for s in sources)
    ):
        errors.append("chart.sources: expected an array of sentences, which Lamp writes")

    headword = chart.get("headword")
    if headword is not None:
        if not isinstance(headword, dict):
            errors.append("chart.headword: expected an object, which Lamp writes")
        if drawn != "card":
            warnings.append("chart.headword: Only a card draws a headword.")

    figures = chart.get("figures")
    if figures is not None:
        if not isinstance(figures, list) or not all(isinstance(name, str) for name in figures):
            errors.append("chart.figures: expected an array of figure names")
        else:
            if drawn != "card":
                warnings.append("chart.figures: Only a card prints figures.")
            unknown = [name for name in figures if name not in CARD_FIGURES]
            if unknown:
                named = ", ".join(f"“{name}”" for name in unknown)
                warnings.append(
                    f"chart.figures: {named} "
                    + ("is not a figure" if len(unknown) == 1 else "are not figures")
                    + " a card prints, so "
                    + ("it is" if len(unknown) == 1 else "they are")
                    + " left out. The figures are "
                    + ", ".join(CARD_FIGURES)
                    + "."
                )
            if len(figures) > CARD_SLOTS:
                warnings.append(
                    f"chart.figures: A card prints {CARD_SLOTS} figures, "
                    "so the rest are not drawn."
                )

    values = chart.get("values")
    if values is None:
        warnings.append(
            "chart.values: no values yet. Lamp works these out from the library when "
            "the deck is built or imported; do not write them by hand."
        )
    elif not isinstance(values, list):
        errors.append("chart.values: expected an array")
    else:
        for index, value in enumerate(values):
            if not isinstance(value, dict):
                continue
            chapters = value.get("chapters")
            if chapters is None:
                continue
            path = f"chart.values[{index}].chapters"
            if drawn != "grid" or grouping != "book":
                errors.append(f"{path}: chapters belong to a grid charted by book")
            elif not isinstance(chapters, list) or not all(
                isinstance(c, (int, float)) and not isinstance(c, bool) for c in chapters
            ):
                errors.append(f"{path}: expected an array of numbers, one per chapter")

        if drawn == "bars" and len(values) > CHART_READABLE_BARS:
            # Bars only. Twenty-seven or sixty-six columns are the point of
            # columns, and a grid and a share have limits of their own.
            warnings.append(
                f"chart.values: {len(values)} bars is hard to read from the back of a "
                "room; chart by section, or narrow the range"
            )
        if drawn == "grid":
            if len(values) > CHART_READABLE_GRID_ROWS:
                warnings.append(
                    f"chart.values: A grid of {len(values)} books is too dense to read. "
                    "Narrow the range."
                )
            if grouping == "book" and any(
                isinstance(v, dict) and v.get("chapters") is None for v in values
            ):
                warnings.append(
                    "chart.values: This grid has no chapters yet. Lamp works them out "
                    "when the deck is built."
                )
        if drawn == "share" and len(values) > CHART_READABLE_SLICES:
            warnings.append(
                f"chart.values: A share of {len(values)} slices cannot be told apart. "
                "Build the deck again to gather the smallest."
            )
    return errors, warnings


def chart_filter_issues(
    filter_: object, grouping: object, feature: str | None
) -> tuple[list[str], list[str]]:
    """Errors and warnings for a chart's `source.filter`.

    A filter keeps the occurrences that match every field it gives. One that
    gives nothing counts everything, and one that keeps a single value of the
    very thing the chart groups by draws one bar; both are warnings, as in
    Lamp.
    """
    if not isinstance(filter_, dict):
        return ["chart.source.filter: expected an object with rendering, form or grammar"], []
    errors: list[str] = []
    warnings: list[str] = []
    for field in ("rendering", "form"):
        if filter_.get(field) is not None and not isinstance(filter_.get(field), str):
            errors.append(f"chart.source.filter.{field}: expected text")
    grammar = filter_.get("grammar")
    grammar_feature_name = None
    if grammar is not None:
        if not isinstance(grammar, dict):
            errors.append(
                "chart.source.filter.grammar: expected an object with a feature and a value"
            )
            grammar = None
        else:
            grammar_feature_name = grammar_feature(grammar.get("feature"))
            if grammar_feature_name is None:
                errors.append(
                    "chart.source.filter.grammar.feature: expected one of "
                    + ", ".join(CHART_GRAMMAR_FEATURES)
                )
            if not isinstance(grammar.get("value"), str):
                errors.append("chart.source.filter.grammar.value: expected text, such as Genitive")
    if errors:
        return errors, warnings

    empty = (
        not nonempty(filter_.get("rendering"))
        and not nonempty(filter_.get("form"))
        and not (isinstance(grammar, dict) and nonempty(grammar.get("value")))
    )
    if empty:
        warnings.append(
            "chart.source.filter: This filter names nothing, so every occurrence is counted."
        )
    narrows_grouping = (
        (grouping == "rendering" and filter_.get("rendering") is not None)
        or (grouping == "form" and filter_.get("form") is not None)
        or (
            grouping == "grammar"
            and grammar is not None
            and grammar_feature_name is not None
            and grammar_feature_name == feature
        )
    )
    if narrows_grouping:
        warnings.append(
            "chart.source.filter: The filter keeps only one of the values this chart "
            "is grouped by, so it draws a single value."
        )
    return errors, warnings


def nonempty(value: object) -> bool:
    # What Lamp trims, zero-width space included.
    return isinstance(value, str) and bool(value.strip(SWIFT_WHITESPACE))


def positive_integer(value: object) -> bool:
    return isinstance(value, int) and not isinstance(value, bool) and value > 0


def validate(deck: object, deck_directory: Path | None = None) -> tuple[list[str], list[str]]:
    errors: list[str] = []
    warnings: list[str] = []

    if not isinstance(deck, dict):
        return (["$: expected a JSON object"], warnings)

    if deck.get("schemaVersion") != 1:
        errors.append("schemaVersion: expected 1")
    if not nonempty(deck.get("id")):
        errors.append("id: a deck ID is required")
    if not nonempty(deck.get("title")):
        errors.append("title: a deck title is required")
    if deck.get("aspectRatio") not in {"widescreen", "standard"}:
        errors.append("aspectRatio: expected widescreen or standard")

    source = deck.get("source")
    if source is not None:
        if not isinstance(source, dict):
            errors.append("source: expected an object")
        else:
            if source.get("kind") not in {"devotional", "writing", "scripture", "standalone"}:
                errors.append("source.kind: unsupported source kind")
            if not nonempty(source.get("id")):
                errors.append("source.id: a linked source ID is required")

    theme = deck.get("theme")
    if not isinstance(theme, dict):
        errors.append("theme: expected an object")
    else:
        if not nonempty(theme.get("id")):
            errors.append("theme.id: a theme ID is required")
        if theme.get("typeface") is not None and not nonempty(theme.get("typeface")):
            errors.append("theme.typeface: expected a font family or system style")
        if theme.get("headingTypeface") is not None and not nonempty(theme.get("headingTypeface")):
            errors.append(
                "theme.headingTypeface: expected a font family or system style; "
                "omit it to use the body's"
            )
        for key in ("backgroundColor", "foregroundColor", "accentColor"):
            value = theme.get(key)
            if not isinstance(value, str) or HEX_COLOR.fullmatch(value) is None:
                errors.append(f"theme.{key}: expected #RRGGBB")
        background = theme.get("backgroundColor", "")
        for key, floor in (("foregroundColor", 4.5), ("accentColor", 3.0)):
            ratio = contrast_ratio(theme.get(key, ""), background)
            if ratio is not None and ratio < floor:
                warnings.append(
                    f"theme.{key}: contrasts with the background at only {ratio:.1f}:1; "
                    f"aim for {floor:.1f}:1 or more"
                )
        highlights = theme.get("highlights")
        if highlights is not None and not isinstance(highlights, dict):
            errors.append("theme.highlights: expected an object of names and #RRGGBB colours")
        elif isinstance(highlights, dict):
            # Held to the accent's 3:1, WCAG's level for large and bold text,
            # which emphasised words on a slide always are.
            for name in sorted(highlights):
                value = highlights[name]
                if not name.strip(SWIFT_WHITESPACE):
                    errors.append("theme.highlights: a highlight needs a name for emphasis to give")
                elif not isinstance(value, str) or HEX_COLOR.fullmatch(value) is None:
                    errors.append(f"theme.highlights.{name}: expected #RRGGBB")
                else:
                    ratio = contrast_ratio(value, background)
                    if ratio is not None and ratio < 3.0:
                        warnings.append(
                            f"theme.highlights.{name}: highlighted words contrast with the "
                            f"background at only {ratio:.1f}:1; aim for 3.0:1 or more"
                        )
                if isinstance(value, str) and HEX_COLOR.fullmatch(name):
                    warnings.append(f"theme.highlights.{name}: {HEX_HIGHLIGHT_NAME}")
        # The deck's type (record 0066): nothing in it stops a deck opening.
        warnings.extend(type_value_issues(theme.get("type"), "theme.type"))

    notes_source = deck.get("speakerNotesSource")
    follows_manuscript = notes_source == "manuscript"
    if notes_source is not None and notes_source not in SPEAKER_NOTES_SOURCES:
        errors.append(
            "speakerNotesSource: expected 'authored' or 'manuscript'"
        )
    if follows_manuscript:
        source = deck.get("source")
        kind = source.get("kind") if isinstance(source, dict) else None
        if kind is None:
            warnings.append(
                "speakerNotesSource: notes follow the manuscript but this deck is "
                "linked to no writing"
            )
        elif kind not in MANUSCRIPT_SOURCE_KINDS:
            warnings.append(
                f"speakerNotesSource: notes can only follow a devotional or writing "
                f"source, and this deck's is {kind!r}"
            )

    # Lamp reads an unknown transition or reveal as its default, so a deck
    # from a newer Lamp still opens; a value of the wrong type stops the
    # whole deck from opening.
    transition = deck.get("transition")
    if transition is not None and not isinstance(transition, str):
        errors.append("transition: expected 'dissolve' or 'cut'")
    elif isinstance(transition, str) and transition not in TRANSITIONS:
        warnings.append(
            f"transition: {transition!r} is not a transition Lamp draws, so slides dissolve; "
            "use 'dissolve' or 'cut'"
        )

    theme_highlights = theme.get("highlights") if isinstance(theme, dict) else None
    highlight_names = set(theme_highlights) if isinstance(theme_highlights, dict) else set()

    slides = deck.get("slides")
    if not isinstance(slides, list) or not slides:
        errors.append("slides: at least one slide is required")
        return errors, warnings

    slide_ids: set[str] = set()
    for slide_index, slide in enumerate(slides):
        path = f"slides[{slide_index}]"
        if not isinstance(slide, dict):
            errors.append(f"{path}: expected an object")
            continue
        slide_id = slide.get("id")
        if not nonempty(slide_id):
            errors.append(f"{path}.id: a slide ID is required")
        elif slide_id in slide_ids:
            errors.append(f"{path}.id: duplicate slide ID {slide_id!r}")
        else:
            slide_ids.add(slide_id)
        if slide.get("layout") not in LAYOUTS:
            errors.append(f"{path}.layout: unsupported layout")
        if not isinstance(slide.get("speakerNotes"), str):
            errors.append(f"{path}.speakerNotes: expected a string")
        elif len(slide["speakerNotes"]) > 5_000:
            warnings.append(f"{path}.speakerNotes: exceeds 5,000 characters")
        if not isinstance(slide.get("isHidden"), bool):
            errors.append(f"{path}.isHidden: expected true or false")
        # A slide's own ground: the words take whichever of the theme's two
        # ground colours reads better on it, as Lamp draws them.
        ground = slide.get("backgroundColor")
        if ground is not None:
            if not isinstance(ground, str) or HEX_COLOR.fullmatch(ground) is None:
                errors.append(f"{path}.backgroundColor: expected #RRGGBB")
            elif isinstance(theme, dict):
                best = max(
                    (contrast_ratio(theme.get(key, ""), ground) or 0.0)
                    for key in ("foregroundColor", "backgroundColor")
                )
                if best < 4.5:
                    warnings.append(
                        f"{path}.backgroundColor: neither of the theme's colours reads well on "
                        f"this background: the words contrast at only {best:.1f}:1; aim for 4.5:1 or more"
                    )
        # A slide's own theme (record 0065), laid over the deck's, on the
        # slide's ground: its own where it has one Lamp reads, else the deck's.
        slide_theme = slide.get("theme")
        if slide_theme is not None:
            if not isinstance(slide_theme, dict):
                warnings.append(
                    f"{path}.theme: a slide's theme is an object of colours, typefaces, highlights and type; "
                    "this one isn't, so the slide takes the deck's"
                )
            else:
                slide_ground = (
                    ground if isinstance(ground, str) and HEX_COLOR.fullmatch(ground) is not None
                    else (theme.get("backgroundColor") if isinstance(theme, dict) else None)
                )
                slide_ground = slide_ground if isinstance(slide_ground, str) else ""
                warnings.extend(slide_theme_issues(slide_theme, slide_ground, f"{path}.theme"))
        slide_highlights = slide_highlight_names(slide, highlight_names)
        variant = slide.get("variant")
        if variant is not None:
            if not isinstance(variant, str):
                errors.append(f"{path}.variant: expected 'statement', 'word' or 'comparison'")
            elif variant not in VARIANTS:
                warnings.append(
                    f"{path}.variant: {variant!r} is not a form Lamp draws, so the slide is drawn plain"
                )
            elif VARIANTS[variant] is not None and slide.get("layout") not in VARIANTS[variant]:
                names = " or ".join(sorted(VARIANTS[variant]))
                warnings.append(
                    f"{path}.variant: a {variant} is a form of a {names} slide; "
                    f"this {slide.get('layout')} slide is drawn plain"
                )
            elif (
                variant == "comparison"
                and isinstance(slide.get("blocks"), list)
                and column_count(slide["blocks"]) < 2
            ):
                warnings.append(
                    f"{path}.variant: a comparison marks the words in which columns differ, "
                    "and this slide has fewer than two"
                )
        # A column too long to mark marks nothing (record 0105).
        if comparison_is_too_long_to_mark(slide):
            warnings.append(
                f"{path}.variant: a column here reads more than {COMPARISON_MOST_WORDS} words, too long to "
                "compare word by word, so where the columns differ isn't marked. Shorten it: a column reads "
                "best at a few dozen words"
            )
        # How a comparison marks its columns (record 0105): read on a
        # comparison only, and a mode Lamp doesn't know reads as the first.
        # Mirrors core's lenient `compare`.
        compare = slide.get("compare")
        if compare is not None:
            compares = variant == "comparison" and slide.get("layout") in VARIANTS["comparison"]
            if not compares:
                warnings.append(f"{path}.compare: only a comparison marks columns, so compare is not read on this slide")
            elif not isinstance(compare, str) or compare not in COMPARE_MODES:
                warnings.append(
                    f"{path}.compare: a comparison's compare is first, majority or each; this one is read as first"
                )
        reveal = slide.get("reveal")
        if reveal is not None and not isinstance(reveal, str):
            errors.append(f"{path}.reveal: expected 'together' or 'stepwise'")
        elif isinstance(reveal, str) and reveal not in REVEALS:
            warnings.append(
                f"{path}.reveal: {reveal!r} is not a way Lamp reveals a slide, so it arrives whole; "
                "use 'stepwise'"
            )
        reveals_emphasis = slide.get("revealsEmphasis")
        if reveals_emphasis is not None and not isinstance(reveals_emphasis, bool):
            errors.append(f"{path}.revealsEmphasis: expected true or false")
        elif reveals_emphasis is True and nothing_to_light(slide):
            warnings.append(
                f"{path}.revealsEmphasis: no words on this slide are emphasised, or only a zoomed "
                "timeline's, which are lit throughout, so there is nothing to light up"
            )
        anchor = slide.get("notesAnchor")
        if anchor is not None and not isinstance(anchor, str):
            errors.append(f"{path}.notesAnchor: expected a string")
        elif isinstance(anchor, str) and not anchor.strip(SWIFT_WHITESPACE):
            errors.append(f"{path}.notesAnchor: cannot be empty; omit it instead")
        elif isinstance(anchor, str) and not follows_manuscript:
            warnings.append(
                f"{path}.notesAnchor: ignored unless speakerNotesSource is 'manuscript'"
            )

        blocks = slide.get("blocks")
        if not isinstance(blocks, list):
            errors.append(f"{path}.blocks: expected an array")
            continue
        if not blocks and slide.get("layout") != "blank":
            errors.append(f"{path}.blocks: this layout requires content")
        # A slide arranged by its author, in frames its blocks name.
        composed = composed_plan(slide, blocks)
        # A slide's design (record 0127), every fault a warning. Mirrors
        # core's `designIssues`.
        warnings.extend(design_warnings(slide, blocks, composed, path))
        if slide.get("composition") is not None:
            composition_errors, composition_warnings = composition_issues(
                slide, composed, path, drawn_theme(theme, slide) if isinstance(theme, dict) else theme, theme,
                1200 if deck.get("aspectRatio") == "standard" else 1600,
            )
            errors.extend(composition_errors)
            warnings.extend(composition_warnings)
        if composed is not None:
            # With why, for a picture or chart (record 0080). Mirrors core's
            # `undrawnMessage(for:)`.
            draws = (
                "a composed slide draws words in its frames, one picture behind them, and the picture or chart "
                "its layout draws beside the words where a frame holds it"
            )
            # Removing the composition is suggested only where the stored
            # layout would draw the block. Mirrors core's `layoutDrawn`.
            stored_variant = slide.get("variant")
            stored_variant = (
                stored_variant if isinstance(stored_variant, str) and VARIANTS.get(stored_variant) is not None
                and slide.get("layout") in VARIANTS[stored_variant] else None
            )
            layout_omits = {i for i, _ in undrawn_blocks(slide.get("layout", ""), blocks, stored_variant, design_still(slide))}
            for index in composed["ignored"]:
                refusal = composed["refusals"].get(index)
                removal = ", or remove the slide's composition, whose layout draws it" if index not in layout_omits else ""
                if refusal is not None:
                    warnings.append(
                        f"{path}.blocks[{index}]: {draws}. This {blocks[index].get('kind')} is not drawn: "
                        f"{refusal_reason(refusal)}{removal}"
                    )
                else:
                    warnings.append(
                        f"{path}.blocks[{index}]: {draws}; this {blocks[index].get('kind')} is not drawn. Move it "
                        f"to another slide{removal}"
                    )
        # One video plays on a slide: the picture behind it's, else the first
        # that has one, of those Lamp can play. Mirrors core.
        # A composed slide plays what it draws: the picture behind it and the
        # one a frame holds (core's record 0069, amended).
        # A background block naming a design's still is drawn as the still,
        # which plays nothing (record 0127); and on a slide that draws a
        # design, only what its layout or composition draws plays, not a
        # picture behind the still displaced. Mirrors core.
        media_still = design_still(slide)
        media_variant = slide.get("variant")
        media_variant = (
            media_variant if isinstance(media_variant, str) and VARIANTS.get(media_variant) is not None
            and slide.get("layout") in VARIANTS[media_variant] else None
        )
        layout_undraws = (
            {i for i, _ in undrawn_blocks(slide.get("layout", ""), blocks, media_variant, media_still)}
            if media_still is not None else set()
        )

        def drawn_media(index: int) -> bool:
            if names_still(blocks[index], media_still):
                return False
            if composed is None:
                return index not in layout_undraws
            held = composed["held"]
            return index == composed["background"] or (held is not None and index == held[2])

        # Those that may loop, as core's `playableLoop` asks it: a picture
        # with a clip plays the clip, never its loop.
        videos = [
            index for index, block in enumerate(blocks)
            if drawn_media(index) and isinstance(block, dict) and block.get("kind") == "image"
            and block.get("clip") is None
            and isinstance(block.get("video"), str) and safe_asset_path(block["video"])
            and video_playable(block["video"])
        ]
        played_video = next((index for index in videos if is_background(blocks[index])), videos[0] if videos else None)
        for index in videos:
            if index != played_video:
                warnings.append(
                    f"{path}.blocks[{index}].video: a slide plays one video, the picture behind it's "
                    "or else the first; this picture is shown still"
                )
        clips = [
            index for index, block in enumerate(blocks)
            if drawn_media(index) and isinstance(block, dict) and block.get("kind") == "image"
            and isinstance(block.get("clip"), dict) and clip_origin(block["clip"].get("source")) is not None
        ]
        played_clip = next((index for index in clips if is_background(blocks[index])), clips[0] if clips else None)
        for index in clips:
            if index != played_clip:
                warnings.append(
                    f"{path}.blocks[{index}].clip: a slide plays one clip, the picture behind it's "
                    "or else the first; this picture is shown still"
                )
        block_ids: set[str] = set()
        for block_index, block in enumerate(blocks):
            block_path = f"{path}.blocks[{block_index}]"
            if not isinstance(block, dict):
                errors.append(f"{block_path}: expected an object")
                continue
            block_id = block.get("id")
            if not nonempty(block_id):
                errors.append(f"{block_path}.id: a block ID is required")
            elif block_id in block_ids:
                errors.append(f"{block_path}.id: duplicate block ID {block_id!r}")
            else:
                block_ids.add(block_id)
            kind = block.get("kind")
            if kind not in BLOCK_KINDS:
                errors.append(f"{block_path}.kind: unsupported content role")
                continue
            # A video's tones (record 0072): never an error, since the words
            # are then judged against every grey, as before.
            range_issue = video_range_issue(block)
            if range_issue is not None:
                warnings.append(f"{block_path}.videoRange: {range_issue}")
            # A wash (record 0111): never an error, since a wash Lamp can't
            # use is drawn as none.
            wash_problem = wash_issue(block)
            if wash_problem is not None:
                warnings.append(f"{block_path}.wash: {wash_problem}")
            list_style = block.get("listStyle")
            if list_style is not None:
                if list_style not in {"unordered", "ordered"}:
                    errors.append(f"{block_path}.listStyle: expected unordered or ordered")
                elif kind != "body":
                    errors.append(f"{block_path}.listStyle: list formatting requires body content")
            scripture_reference = block.get("scriptureReference")
            if scripture_reference is not None:
                reference_path = f"{block_path}.scriptureReference"
                if not isinstance(scripture_reference, dict):
                    errors.append(f"{reference_path}: expected an object")
                else:
                    if kind != "scripture":
                        errors.append(f"{reference_path}: requires scripture content")
                    if not nonempty(scripture_reference.get("translationID")):
                        errors.append(f"{reference_path}.translationID: a translation ID is required")
                    for key in ("bookNumber", "chapterNumber", "startVerse", "endVerse"):
                        if not positive_integer(scripture_reference.get(key)):
                            errors.append(f"{reference_path}.{key}: expected a positive integer")
                    start_verse = scripture_reference.get("startVerse")
                    end_verse = scripture_reference.get("endVerse")
                    if positive_integer(start_verse) and positive_integer(end_verse) and end_verse < start_verse:
                        errors.append(f"{reference_path}: endVerse must not precede startVerse")
            if kind == "image":
                asset_path = block.get("assetPath")
                if not nonempty(asset_path):
                    errors.append(f"{block_path}.assetPath: an image path is required")
                elif not safe_asset_path(asset_path):
                    errors.append(
                        f"{block_path}.assetPath: use a relative path inside the "
                        "presentation folder, such as Assets/photo.jpg"
                    )
                if not nonempty(block.get("altText")):
                    warnings.append(f"{block_path}.altText: describe the picture; VoiceOver reads the description while presenting, an untitled slide is listed by it, and an agent working on the deck learns from it what the picture shows")
            # A focus moves the crop of a picture behind the slide; a tint is
            # drawn on any picture. Lamp reads an unknown tint as none, but a
            # value of the wrong type stops the deck opening.
            focus = block.get("focus")
            if focus is not None:
                values = [focus.get(axis) for axis in ("x", "y")] if isinstance(focus, dict) else []
                if len(values) != 2 or not all(
                    isinstance(v, (int, float)) and not isinstance(v, bool) and 0 <= v <= 1 for v in values
                ):
                    errors.append(f"{block_path}.focus: expected {{\"x\": 0-1, \"y\": 0-1}}")
                elif kind != "image":
                    warnings.append(f"{block_path}.focus: only a picture has a focus")
                elif block.get("placement") != "background":
                    warnings.append(
                        f"{block_path}.focus: a focus moves a picture behind the slide, which is cropped "
                        "to fill it; a picture beside the words is shown whole"
                    )
            # A body block's lines drawn as a figure; anything that does not know
            # the figure shows the lines as a list. Mirrors `figureIssues`.
            figure = block.get("figure")
            if figure is not None:
                if not isinstance(figure, str):
                    errors.append(f"{block_path}.figure: expected 'timeline', 'chiasm' or 'parallel'")
                elif figure not in FIGURES:
                    warnings.append(f"{block_path}.figure: {figure!r} is not a figure Lamp draws, so the lines are drawn as text")
                elif figure != "none":
                    warnings.extend(figure_warnings(figure, block, block_path))
                    if kind == "body" and composed is not None and block_index in composed["drawn"]:
                        warnings.append(
                            f"{block_path}.figure: in a frame a figure's lines are drawn as text; "
                            "give the figure a slide of its own to draw it"
                        )
                    elif kind == "body" and slide.get("layout") not in FIGURE_LAYOUTS:
                        warnings.append(
                            f"{block_path}.figure: a {slide.get('layout')} slide draws a figure's lines "
                            "as a list; a figure is drawn on title-and-body, blank, scripture and "
                            "quotation slides"
                        )
            frame = block.get("frame")
            if frame is not None:
                if not isinstance(frame, str):
                    warnings.append(
                        f"{block_path}.frame: this block's frame isn't a name Lamp can read, so Lamp reads the "
                        "block as naming no frame"
                    )
                elif is_background(block):
                    warnings.append(
                        f"{block_path}.frame: a picture behind the slide fills it, so its frame is not read; a "
                        "frame holds words, and the picture or chart the layout draws beside them"
                    )
                elif kind not in FRAMED_KINDS:
                    # A picture or chart a frame doesn't hold is said not to
                    # be drawn, with why, at the block itself (record 0080).
                    if composed is None:
                        warnings.append(
                            f"{block_path}.frame: this slide has no frame Lamp draws, so this block's frame is not read"
                        )
                elif composed is None:
                    warnings.append(f"{block_path}.frame: this slide has no frame Lamp draws, so the block is drawn by its layout")
                elif block_index in composed["strays"]:
                    # Where the plan put it. Mirrors core's use of
                    # `home(of:)` (record 0080).
                    home = next((name for _, name, members in composed["frames"] if block_index in members), "")
                    held = composed["held"]
                    under = block_index == composed["picture_caption"] and held is not None and held[1] == home
                    warnings.append(
                        f"{block_path}.frame: this slide draws no frame named '{frame}'; the block is drawn in frame "
                        f"'{home}'" + (
                            f", under the {'chart' if blocks[held[2]].get('kind') == 'chart' else 'picture'} it captions"
                            if under else ""
                        )
                    )
            map_options = block.get("map")
            if map_options is not None:
                route = map_options.get("route") if isinstance(map_options, dict) else None
                if not isinstance(map_options, dict) or (route is not None and not isinstance(route, bool)):
                    errors.append(f"{block_path}.map: expected {{\"route\": true or false}}")
                if block.get("figure") != "map":
                    warnings.append(f"{block_path}.map: only a map figure reads map options; this block is drawn without them")
            zoom = block.get("zoom")
            if zoom is not None:
                zoom_errors, zoom_warnings = zoom_issues(zoom, block, block_path)
                errors.extend(zoom_errors)
                warnings.extend(zoom_warnings)
            tint = block.get("tint")
            if tint is not None:
                if not isinstance(tint, str):
                    errors.append(f"{block_path}.tint: expected 'duotone' or 'muted'")
                elif tint not in TINTS:
                    warnings.append(f"{block_path}.tint: {tint!r} is not a tint Lamp draws, so the picture is drawn as it is")
                elif tint != "none" and kind != "image":
                    warnings.append(f"{block_path}.tint: only a picture can be tinted")
            clip = block.get("clip")
            if clip is not None:
                clip_errors, clip_warnings = clip_warnings_and_errors(
                    clip, kind, block.get("video") is not None, block_path
                )
                errors.extend(clip_errors)
                warnings.extend(clip_warnings)
            # Lamp reads an unknown motion as none, so the picture is still.
            motion = block.get("motion")
            if motion is not None:
                if not isinstance(motion, str):
                    errors.append(f"{block_path}.motion: expected 'drift'")
                elif motion not in MOTIONS:
                    warnings.append(f"{block_path}.motion: {motion!r} is not a motion Lamp draws, so the picture is still")
                elif motion != "none" and kind != "image":
                    warnings.append(f"{block_path}.motion: only a picture can drift")
            # A video plays in a picture's place while presenting; the
            # picture stays as its still. Mirrors core's checks on `video`.
            video = block.get("video")
            if video is not None:
                if not isinstance(video, str):
                    errors.append(f"{block_path}.video: expected a path such as Assets/clip.mp4")
                elif not safe_asset_path(video):
                    errors.append(
                        f"{block_path}.video: use a relative path inside the presentation folder, "
                        "such as Assets/clip.mp4"
                    )
                elif kind != "image":
                    warnings.append(f"{block_path}.video: only a picture can play a video; this one is not played")
                elif not video_playable(video):
                    warnings.append(f"{block_path}.video: Lamp plays .mp4, .mov and .m4v video; this picture is shown still")
            placement = block.get("placement")
            if placement is not None:
                if placement not in PLACEMENTS:
                    errors.append(f"{block_path}.placement: expected 'background'")
                elif kind != "image":
                    errors.append(f"{block_path}.placement: placement requires image content")
            # A picture has no text, and a chart's text is an optional heading
            # over it, as Lamp reads them.
            if kind not in {"image", "chart"} and not nonempty(block.get("text")):
                errors.append(f"{block_path}.text: content cannot be empty")
            text = block.get("text", "")
            if kind == "title" and isinstance(text, str) and len(text) > 90:
                warnings.append(f"{block_path}.text: title may be too long")
            if kind == "body" and isinstance(text, str) and shown_text_length(block, slide.get("layout")) > 700:
                warnings.append(f"{block_path}.text: body may be too dense")
            typography = block.get("typography")
            if typography is not None and typography not in TYPOGRAPHY:
                errors.append(f"{block_path}.typography: expected 'verbatim'")
            if (
                kind in {"quotation", "scripture"}
                and typography != "verbatim"
                and slide.get("layout") in QUOTE_TYPOGRAPHY_LAYOUTS
                and isinstance(text, str)
                and has_typed_outer_quotation_marks(text)
            ):
                warnings.append(
                    f"{block_path}.text: Lamp adds the quotation marks; remove these"
                )
            check = block.get("manuscriptCheck")
            if check is not None:
                if check not in MANUSCRIPT_CHECKS:
                    errors.append(f"{block_path}.manuscriptCheck: expected 'skip'")
                elif kind not in {"quotation", "scripture"}:
                    warnings.append(
                        f"{block_path}.manuscriptCheck: only quotation and scripture "
                        "content is checked against the manuscript, so this has no effect"
                    )
            emphasis_errors, emphasis_warnings = emphasis_issues(block, slide_highlights)
            errors.extend(f"{block_path}.{issue}" for issue in emphasis_errors)
            warnings.extend(f"{block_path}.{issue}" for issue in emphasis_warnings)

            chart_errors, chart_warnings = chart_issues(block)
            errors.extend(f"{block_path}.{issue}" for issue in chart_errors)
            warnings.extend(f"{block_path}.{issue}" for issue in chart_warnings)

        # Images the deck names but nobody delivered. They render as
        # placeholders rather than failing, so this is a warning. A composed
        # slide draws the picture behind it and the one a frame holds; another
        # picture's file still matters to a Lamp that draws the layout, where
        # it draws it.
        # Mirrors core's asset-aware validate.
        if isinstance(blocks, list) and deck_directory is not None:
            plain_variant = slide.get("variant")
            plain_variant = (
                plain_variant
                if isinstance(plain_variant, str)
                and VARIANTS.get(plain_variant) is not None
                and slide.get("layout") in VARIANTS[plain_variant]
                else None
            )
            layout_leaves = {i for i, _ in undrawn_blocks(slide.get("layout", ""), blocks, plain_variant, design_still(slide))}

            def missing(index: int, field: str, file: str, what: str, otherwise: str) -> str:
                if composed is not None and index in composed["ignored"]:
                    if index not in layout_leaves:
                        return (
                            f"{path}.blocks[{index}].{field}: no file at {file!r}; the composed slide doesn't "
                            f"draw this picture, but a Lamp that draws its layout {what}"
                        )
                    return (
                        f"{path}.blocks[{index}].{field}: no file at {file!r}; neither the composed slide "
                        "nor its layout draws this picture"
                    )
                return f"{path}.blocks[{index}].{field}: no file at {file!r}; {otherwise}"

            # A design's still that isn't here draws the slide's ground (record
            # 0127).
            still = design_still(slide)
            if still is not None and not still_opens(deck_directory, still):
                warnings.append(
                    f"{path}.design.still: no file at {still!r}; the slide draws its ground behind the words "
                    "until the design's still is delivered beside the deck"
                )
            for index, block in enumerate(blocks):
                if not isinstance(block, dict) or block.get("kind") != "image":
                    continue
                asset = block.get("assetPath")
                if isinstance(asset, str) and safe_asset_path(asset) and not file_is_there(deck_directory / asset):
                    # A held picture's placeholder takes only the room its
                    # caption leaves (record 0080). Mirrors core.
                    held = composed is not None and composed["held"] is not None and composed["held"][2] == index
                    warnings.append(missing(
                        index, "assetPath", asset, "shows a placeholder for it",
                        "the picture a frame holds can't be shown until the image is delivered beside the deck; "
                        "Lamp draws a placeholder where the frame leaves it room"
                        if held else "the slide renders a placeholder until the image is delivered beside the deck",
                    ))
                clip = block.get("clip")
                origin = clip_origin(clip.get("source")) if isinstance(clip, dict) else None
                if origin and origin[0] == "file" and not file_is_there(deck_directory / origin[1]):
                    warnings.append(missing(
                        index, "clip", origin[1], "shows it still",
                        "the picture is shown still until the clip is delivered beside the deck",
                    ))
                video = block.get("video")
                if isinstance(video, str) and safe_asset_path(video) and not file_is_there(deck_directory / video):
                    warnings.append(missing(
                        index, "video", video, "shows it still",
                        "the picture is shown still until the video is delivered beside the deck",
                    ))

        # Videos a deck carries that are too big, or that not every device
        # plays: warnings pointing to prepare_video, so decks already made
        # keep opening.
        if isinstance(blocks, list) and deck_directory is not None:
            for index, block in enumerate(blocks):
                if not isinstance(block, dict) or block.get("kind") != "image":
                    continue
                # A range measured from another file than the one there now.
                video_range = block.get("videoRange")
                file = moving_file(block)
                if video_range_greys(video_range) is not None and file is not None and safe_asset_path(file):
                    measured = byte_count(video_range.get("bytes"))
                    size = open_size(deck_directory, file)
                    if measured is not None and size is not None and size != measured:
                        warnings.append(
                            f"{path}.blocks[{index}].videoRange: this range was measured from a file of "
                            f"{measured} bytes, and {file!r} is {size}: it has changed since, so the words "
                            "are judged against every grey. Measure it again with prepare_video or "
                            "render_animation, or remove videoRange"
                        )
                clip = block.get("clip")
                origin = clip_origin(clip.get("source")) if isinstance(clip, dict) else None
                named = [
                    ("video", block.get("video"), LOOP_LIMIT, "a moving background"),
                    ("clip", origin[1] if origin and origin[0] == "file" else None, CLIP_LIMIT, "a clip"),
                ]
                for field, video, limit, use in named:
                    if not isinstance(video, str) or not safe_asset_path(video):
                        continue
                    for advice in video_advice(video, deck_directory, limit, use):
                        warnings.append(f"{path}.blocks[{index}].{field}: {advice}")

        # Several passages sharing one attribution read as one passage with
        # a list of sources under it; on an arranged slide too, whose
        # passages are paired by the stored order (record 0070).
        # An arranged slide is read as its projection is, by the layout it
        # is projected as.
        read_layout, read_blocks = slide.get("layout"), blocks
        if isinstance(blocks, list) and composed is not None:
            read_layout, _, items = layout_reading(slide, blocks, composed)
            read_blocks = [dict(blocks[index], kind=kind) for index, kind in items]
        if isinstance(blocks, list) and read_layout in QUOTE_GROUP_LAYOUTS:
            # A block with no words is drawn by no layout, a citation included.
            groups = [
                g for g in quote_groups([b for b in read_blocks if isinstance(b, dict) and nonempty(b.get("text"))])
                if g[0] > 0
            ]
            if len(groups) == 1 and groups[0][0] > 1 and groups[0][1] == 1:
                warnings.append(
                    f"{path}.blocks: {groups[0][0]} quotations share one citation; "
                    "give each its own, directly after it"
                )
        # Frames place words and never pair them (record 0070).
        if isinstance(blocks, list) and composed is not None:
            warnings.extend(attribution_warnings(slide, blocks, composed, path))

        # Blocks the layout will never draw. Saying nothing here is what sent
        # deck authors to read the renderer to find out why a slide was bare.
        if isinstance(blocks, list) and composed is None:
            layout_variant = slide.get("variant")
            drawn_variant = (
                layout_variant
                if isinstance(layout_variant, str)
                and VARIANTS.get(layout_variant) is not None
                and slide.get("layout") in VARIANTS[layout_variant]
                else None
            )
            for index, kind in undrawn_blocks(slide.get("layout", ""), blocks, drawn_variant, design_still(slide)):
                layout = str(slide.get("layout"))
                warnings.append(
                    f"{path}.blocks[{index}]: A {layout} slide does not draw "
                    f"{kind} content{ignored_hint(layout, kind)}. "
                    "Move it to another slide or change the layout."
                )

            under_title = slide.get("layout") in UNDER_TITLE_LAYOUTS
            # A title's body block is the line under its heading, not prose.
            counted = (
                {"scripture", "quotation", "citation"}
                if under_title
                else {"body", "scripture", "quotation", "citation"}
            )
            drawn_text = sum(
                shown_text_length(block, slide.get("layout"))
                for block in blocks
                if isinstance(block, dict) and block.get("kind") in counted
            )
            # A picture behind the slide leaves the prose the whole slide.
            has_image = any(
                isinstance(block, dict) and block.get("kind") == "image"
                and not is_background(block)
                for block in blocks
            )
            ceiling = CROWDING_CEILING // 2 if has_image or under_title else CROWDING_CEILING
            if drawn_text > ceiling:
                if under_title:
                    where = "the passages under this slide's title"
                elif has_image:
                    where = "the half of this slide left by its image"
                else:
                    where = "this slide"
                warnings.append(
                    f"{path}.blocks: about {drawn_text} characters of text for {where}; "
                    "text shrinks to fit before it is clipped, so split this across slides"
                )

    return errors, warnings


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: validate_deck.py <presentation.lampdeck>", file=sys.stderr)
        return 2
    path = Path(sys.argv[1])
    try:
        document = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        print(f"ERROR {path}: {error}", file=sys.stderr)
        return 1

    errors, warnings = validate(document, deck_directory=path.resolve().parent)
    if document.get("speakerNotesSource") == "manuscript" and not any(
        isinstance(slide, dict)
        and isinstance(slide.get("notesAnchor"), str)
        and slide["notesAnchor"].strip(SWIFT_WHITESPACE)
        for slide in document.get("slides", [])
        if isinstance(slide, dict)
    ):
        warnings.append(
            "slides: notes follow the manuscript but no slide says where its passage "
            "begins; give each spoken slide a notesAnchor"
        )
    if document.get("speakerNotesSource") == "manuscript":
        print(
            "NOTE anchors are resolved against the manuscript by "
            "`lamp-mcp --build-deck`, which this script cannot do."
        )
    for warning in warnings:
        print(f"WARNING {warning}")
    for error in errors:
        print(f"ERROR {error}", file=sys.stderr)
    if errors:
        print(f"Invalid Lamp deck: {len(errors)} error(s), {len(warnings)} warning(s)", file=sys.stderr)
        return 1
    print(f"Valid Lamp deck: {len(document['slides'])} slide(s), {len(warnings)} warning(s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
