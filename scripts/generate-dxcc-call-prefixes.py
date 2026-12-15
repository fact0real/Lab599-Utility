#!/usr/bin/env python3
"""Expand the ARRL current-entity prefix column into callsign lookup prefixes."""

import json
import re
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / "Resources/DXCCEntities-2026-01.json"

# The PDF's superscript note numbers are flattened into the text extracted from
# its Prefix column. Keep those adjustments tied to the ARRL DXCC entity code.
CLEAN_PREFIX_BY_CODE = {
    "246": "1A0",  # 1A¹: unofficial 1A0 prefix
    "004": "3B6, 7",
    "444": "5T",  # trailing 2 is footnote 2
    "187": "5U",  # trailing 3 is footnote 3
    "514": "4O",
    "511": "4W",  # the trailing 44 is the PDF footnote marker
    "492": "7O",
    "456": "6V-6W",
    "497": "9A",
    "424": "9G",
    "299": "9M2, 4",
    "046": "9M6, 8",
    "503": "OK-OL",
    "504": "OM",
    "404": "9U",
    "381": "9V",
    "454": "9X",
    "506": "BS7",
    "505": "BV9P",
    "411": "D6",
    "230": "DA-DR",
    "051": "E3",
    "510": "E4",
    "501": "E7",
    "012": "VP2E",
    "096": "VP2M",
    "065": "VP2V",
    "512": "FK, TX",
    "169": "FH, TO",
    "516": "FJ, TO",
    "099": "FT/G, TO",
    "124": "FT/J, FT/E, TO",
    "508": "FO, TX",
    "036": "FO, TX",
    "175": "FO, TX",
    "509": "FO, TX",
    "507": "H40",
    "515": "KH8",  # trailing 48 is footnote 48
    "022": "T8",  # trailing 21 is footnote 21
    "043": "KP5",  # trailing 22 is footnote 22
    "177": "JD1",
    "192": "JD1",
    "291": "K, W, N, AA-AK",
    "006": "KL, AL, NL, WL",
    "163": "P2",
    "091": "P4",
    "344": "P5",
    "517": "PJ2",
    "520": "PJ4",
    "519": "PJ5, PJ6",
    "518": "PJ7",
    "302": "S0",
    "499": "S5",
    "282": "T2",
    "031": "T31",
    "408": "TL",
    "412": "TN",
    "420": "TR",
    "410": "TT",
    "428": "TU",
    "416": "TY",
    "442": "TZ",
    "480": "XT",
    "249": "V4",
    "173": "V6",
    "513": "VP6",
    "327": "YB-YH",  # trailing 40 is footnote 40
    "521": "Z8",
    "502": "Z3",
    "522": "Z6",
    "283": "ZC4",
}

# These spellings in the ARRL table encode the ITU callsign suffixes for the
# two headquarters entities; they are expanded to the complete issued calls.
EXPLICIT_PREFIXES_BY_CODE = {
    "117": ["4U1ITU"],  # ITU HQ
    "289": ["4U1UN"],  # United Nations HQ
    "013": ["CE9", "KC4"],  # Antarctica
}

def russian_prefixes(digits: str, exclude: tuple[str, ...] = ()) -> list[str]:
    """Expand the Russian rows, where the call-area digit selects the entity.

    The table gives "UA-UI1-7 RA-RZ" for European Russia and "UA-UI8,9,0 RA-RZ"
    for Asiatic Russia. Read literally, RA-RZ belongs to both rows and UA-UI8
    is not a range the generic expander understands, which left every R-series
    call and most Asiatic U-series calls without an entity. The digit ranges
    apply to both series, and calls of the form R + digit are in the same block.
    """
    prefixes = [f"U{chr(letter)}{digit}" for letter in range(ord("A"), ord("I") + 1) for digit in digits]
    prefixes += [f"R{chr(letter)}{digit}" for letter in range(ord("A"), ord("Z") + 1) for digit in digits]
    prefixes += [f"R{digit}" for digit in digits]
    return [prefix for prefix in prefixes if prefix not in exclude]


# Kaliningrad is listed as "UA2, RA2"; those two stay with it rather than with
# the European Russia ranges that would otherwise also contain them.
EXPLICIT_PREFIXES_BY_CODE.update({
    "054": russian_prefixes("1234567", exclude=("UA2", "RA2")),  # European Russia
    "015": russian_prefixes("890"),  # Asiatic Russia
})

# The table lists only the G series for the United Kingdom entities. UK calls
# also use the M and 2 series, and in all three the second character names the
# entity (D Isle of Man, I Northern Ireland, J Jersey, M Scotland, U Guernsey,
# W Wales; club calls use T, N, H, S, P, C and X for England). Without these an
# MM0 or MI0 call resolves to England through the bare M prefix, and 2E0 and
# the other 2-series calls resolve to nothing.
EXPLICIT_PREFIXES_BY_CODE.update({
    "223": ["G", "GX", "M", "MX", "2E"],  # England
    "114": ["GD", "GT", "MD", "MT", "2D"],  # Isle of Man
    "265": ["GI", "GN", "MI", "MN", "2I"],  # Northern Ireland
    "122": ["GJ", "GH", "MJ", "MH", "2J"],  # Jersey
    "279": ["GM", "GS", "MM", "MS", "2M"],  # Scotland
    "106": ["GU", "GP", "MU", "MP", "2U"],  # Guernsey
    "294": ["GW", "GC", "MW", "MC", "2W"],  # Wales
})

# The document gives no prefix for Spratly Is. and repeats identical prefixes
# for entities such as 3D2, 3Y, CE0, E5, FO/TX, HK0, JD1, KH8, VK0 and VP0.
# Those cannot be distinguished from the callsign prefix alone and stay unset.
UNRESOLVED_CODES = {
    "024", "199", "191", "234", "036", "175", "508", "509",
    "161", "216", "177", "192", "111", "153", "177", "192",
    "235", "238", "240", "241",
}


def expand_range(token: str) -> list[str]:
    """Expand compact letter ranges such as 5H-5I and EA6-EH6."""
    if "-" not in token:
        return [token]
    if token.count("-") >= 2:
        match = re.fullmatch(r"([A-Z]{2})-([A-Z]{2})([0-9])-([0-9])", token)
        if match and match.group(1) == "UA" and match.group(2) == "UI":
            first, last = map(ord, (match.group(1)[1], match.group(2)[1]))
            return [f"U{chr(letter)}{digit}"
                    for letter in range(first, last + 1)
                    for digit in range(int(match.group(3)), int(match.group(4)) + 1)]
        raise ValueError(f"Unrecognized prefix range: {token}")

    left, right = token.split("-", 1)
    if right.isdigit():  # C8-9 means C8 and C9.
        head = re.match(r"^(.*?)[0-9]+$", left)
        if not head:
            raise ValueError(f"Unrecognized abbreviated prefix range: {token}")
        return [f"{head.group(1)}{n}" for n in range(int(left[len(head.group(1)):]), int(right) + 1)]

    common = 0
    while common < min(len(left), len(right)) and left[common] == right[common]:
        common += 1
    if common == 0 and left[-1:] == right[-1:] and left[:-1].isdigit() and right[:-1].isdigit():
        start, end = int(left[:-1]), int(right[:-1])
        return [f"{n}{left[-1]}" for n in range(start, end + 1)]
    if common == 0 or len(left) != len(right) or left[common + 1:] != right[common + 1:]:
        # Some island entries name a start and an explicit fully-qualified
        # endpoint, e.g. PP0-PY0F; both endpoints are valid call prefixes.
        if left[0] == right[0] and left < right:
            return [left, right]
        raise ValueError(f"Unrecognized prefix range: {token}")
    start, end = left[common], right[common]
    if not start.isalpha() or not end.isalpha() or ord(start) > ord(end):
        raise ValueError(f"Unrecognized prefix range: {token}")
    return [left[:common] + chr(c) + left[common + 1:]
            for c in range(ord(start), ord(end) + 1)]


def expand_prefix_text(raw: str) -> list[str]:
    text = re.sub(r"[*#^]", "", raw).replace("_", " ")
    text = re.sub(r"\s+", " ", text).strip()
    tokens = [token for part in text.split(",") for token in part.split() if token]
    expanded: list[str] = []
    for token in tokens:
        if token.isdigit() and expanded:
            # ARRL's abbreviated comma list repeats the leading portion:
            # 3B6, 7 -> 3B6, 3B7; KH6,7 -> KH6, KH7.
            prior = expanded[-1]
            head = re.match(r"^(.*?)[0-9]+$", prior)
            if head:
                expanded.append(head.group(1) + token)
                continue
        expanded.extend(expand_range(token))
    return expanded


def main() -> None:
    document = json.loads(CATALOG.read_text())
    entities = document["entities"]
    prefix_lists: dict[str, list[str]] = {}
    for entity in entities:
        code = entity["dxccCode"]
        raw = CLEAN_PREFIX_BY_CODE.get(code, entity["prefix"])
        prefixes = EXPLICIT_PREFIXES_BY_CODE.get(code)
        if prefixes is None:
            prefixes = expand_prefix_text(raw) if raw else []
        if code in UNRESOLVED_CODES:
            prefixes = [p for p in prefixes if p not in {"3Y", "E5", "FO", "TX", "HK0", "JD1", "VK0", "VP0"}]
        prefix_lists[code] = list(dict.fromkeys(prefixes))

    owners: dict[str, set[str]] = defaultdict(set)
    for code, prefixes in prefix_lists.items():
        for prefix in prefixes:
            owners[prefix].add(code)
    # A literal prefix shared by different entities is not enough to assign
    # DXCC. Keep only the explicit longer discriminator in that case.
    duplicate_prefixes = {p for p, codes in owners.items() if len(codes) > 1}
    for code, prefixes in prefix_lists.items():
        prefix_lists[code] = [p for p in prefixes if p not in duplicate_prefixes]
        entity = next(e for e in entities if e["dxccCode"] == code)
        entity["callPrefixes"] = prefix_lists[code]

    document["prefixMappingSource"] = "ARRL DXCC Current Entities, January 2026; compact prefix ranges expanded locally"
    CATALOG.write_text(json.dumps(document, ensure_ascii=False, indent=2) + "\n")
    unresolved = [e["dxccCode"] for e in entities if not e["callPrefixes"]]
    print(f"entities={len(entities)}; distinct prefixes={len(owners)}; shared literal prefixes={len(duplicate_prefixes)}")
    print("entities without a unique automatic prefix:", ", ".join(unresolved))


if __name__ == "__main__":
    main()
