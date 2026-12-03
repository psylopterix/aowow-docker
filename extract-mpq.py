import os
import pathlib
import re
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

WOW = pathlib.Path("/wow-data")
BASE_OUT = pathlib.Path(os.environ.get("MPQ_OUT_DIR", "/mpqdata"))

KNOWN_LOCALES = [
    "enus", "engb", "dede", "frfr", "eses", "esmx",
    "ruru", "kokr", "zhcn", "zhtw", "ptbr", "ptpt", "itit"
]


def parse_mpq_locales(raw: str | None) -> list[str]:
    if raw is None:
        return []
    parts = [p for p in re.split(r"[,\s]+", raw.strip()) if p]
    return parts


def find_ci(base: pathlib.Path, name: str):
    if not base.exists() or not base.is_dir():
        return None
    for p in base.iterdir():
        if p.name.lower() == name.lower():
            return p
    return None


def normalize_locale_code(code: str) -> str:
    return "".join(ch for ch in code.lower() if ch.isalnum())


def detect_client_locales(wow: pathlib.Path) -> list[str]:
    if not wow.exists() or not wow.is_dir():
        return []

    locales = []
    seen = set()
    for entry in sorted(wow.iterdir(), key=lambda x: x.name.lower()):
        if not entry.is_dir():
            continue
        code = entry.name.lower()
        if code in KNOWN_LOCALES and code not in seen:
            locales.append(entry.name)
            seen.add(code)

    return locales


def canonical_output_locale(locale: str) -> str:
    # AoWoW stores both enUS and enGB client files under setup/mpqdata/enus
    code = normalize_locale_code(locale)
    return "enus" if code in ("enus", "engb") else code


def select_primary_locale(locales: list[str]) -> str:
    # Prefer enUS, then enGB, so the English locale files always win over other
    # locales when both map to setup/mpqdata/enus.
    for preferred in ("enus", "engb"):
        for locale in locales:
            if normalize_locale_code(locale) == preferred:
                return locale
    return locales[0]


def resolve_requested_locales(raw: str | None, detected: list[str]) -> list[str]:
    requested = parse_mpq_locales(raw)
    if not requested:
        return detected

    detected_by_code = {normalize_locale_code(loc): loc for loc in detected}
    missing = []
    resolved = []
    resolved_codes = set()
    for loc in requested:
        code = normalize_locale_code(loc)
        if not code:
            missing.append(loc)
            continue
        actual = detected_by_code.get(code)
        if not actual:
            missing.append(loc)
            continue
        if code not in resolved_codes:
            resolved.append(actual)
            resolved_codes.add(code)

    if missing:
        detected_display = ", ".join(detected) if detected else "(none)"
        missing_display = ", ".join(missing)
        print(
            f"ERROR: Requested MPQ locale(s) not found or unsupported: {missing_display}. "
            f"Locales found in {WOW}: {detected_display}",
            file=sys.stderr,
        )
        sys.exit(1)

    return resolved


def run_extract(sub: str, names: list[str], out: pathlib.Path, patterns: list[str]) -> int:
    d = WOW if sub == "." else find_ci(WOW, sub)
    if not d or not d.is_dir():
        return 0
    out.mkdir(parents=True, exist_ok=True)
    extracted = 0
    for n in names:
        f = find_ci(d, n)
        if f and f.is_file():
            print(f"-> Extracting {f} -> {out}", flush=True)
            for pat in patterns:
                res = subprocess.run(
                    ["MPQExtractor", "-f", "-c", "-o", str(out), str(f), "-e", pat],
                    check=False
                )
                if res.returncode != 0:
                    print(f"ERROR: MPQExtractor failed on {f} (pattern {pat}) with exit code {res.returncode}", file=sys.stderr)
                    sys.exit(res.returncode)
            extracted += 1
    return extracted


def locale_archives(code: str) -> list[str]:
    c = code.lower()
    # Proper patch precedence: older backup/base first, expansion/lichking overrides next, numbered patches last
    return [
        f"backup-{c}.mpq",
        f"base-{c}.mpq",
        f"expansion-locale-{c}.mpq",
        f"expansion-speech-{c}.mpq",
        f"lichking-locale-{c}.mpq",
        f"lichking-speech-{c}.mpq",
        f"locale-{c}.mpq",
        f"speech-{c}.mpq",
        f"patch-{c}.mpq",
        f"patch-{c}-2.mpq",
        f"patch-{c}-3.mpq",
    ]


def convert_audio(p: pathlib.Path):
    if p.stat().st_size == 0:
        return
    out = pathlib.Path(str(p) + "_")
    if p.suffix.lower() == ".wav":
        cmd = ["ffmpeg", "-loglevel", "error", "-y", "-i", str(p), "-acodec", "libvorbis", "-f", "ogg", str(out)]
    else:
        cmd = ["ffmpeg", "-loglevel", "error", "-y", "-i", str(p), "-acodec", "libmp3lame", "-f", "mp3", str(out)]
    res = subprocess.run(cmd, check=False)
    if res.returncode != 0 or not out.exists():
        raise RuntimeError(f"ffmpeg failed on {p} (exit code {res.returncode})")
    p.unlink()


def main():
    if not WOW.is_dir() or not any(WOW.iterdir()):
        print(f"ERROR: {WOW} is empty, missing, or not a directory. Check WOW_DATA_DIR in your .env file.", file=sys.stderr)
        sys.exit(1)

    detected_locales = detect_client_locales(WOW)
    if not detected_locales:
        print(f"ERROR: No WoW locale directories (e.g. enUS, enGB, deDE) found in {WOW}.", file=sys.stderr)
        sys.exit(1)

    print(f"-> Detected client locales: {', '.join(detected_locales)}", flush=True)

    mpq_locales_raw = os.environ.get("MPQ_LOCALES")
    selected_locales = resolve_requested_locales(mpq_locales_raw, detected_locales)
    if mpq_locales_raw and mpq_locales_raw.strip():
        print(f"-> Extracting selected locales: {', '.join(selected_locales)}", flush=True)
    else:
        print(f"-> Extracting all detected locales: {', '.join(selected_locales)}", flush=True)

    primary_loc = select_primary_locale(selected_locales)
    primary_out = BASE_OUT / canonical_output_locale(primary_loc)

    base_archives = [
        "common.mpq", "common-2.mpq", "expansion.mpq", "lichking.mpq",
        "patch.mpq", "patch-2.mpq", "patch-3.mpq"
    ]
    full_patterns = [r"DBFilesClient\*", r"Interface\*", r"Sound\*"]
    loc_patterns = [r"DBFilesClient\*", r"Interface\FrameXML\GlobalStrings.lua", r"Interface\WorldMap\*", r"Sound\*"]

    if run_extract(".", base_archives, primary_out, full_patterns) == 0:
        print(f"ERROR: No base MPQ archives (common.mpq, etc.) found in {WOW}.", file=sys.stderr)
        sys.exit(1)

    # Extract the primary locale last so it wins when another locale (enGB)
    # writes into the same setup/mpqdata/enus output directory.
    ordered_locales = [loc for loc in selected_locales if loc != primary_loc] + [primary_loc]
    for loc in ordered_locales:
        out_dir = BASE_OUT / canonical_output_locale(loc)
        patterns = full_patterns if loc == primary_loc else loc_patterns
        extracted = run_extract(loc, locale_archives(loc), out_dir, patterns)
        if extracted == 0:
            print(f"WARNING: No locale MPQ archives extracted for {loc} from {WOW / loc}.", file=sys.stderr)

    audio_files = [
        p for loc_dir in BASE_OUT.iterdir() if loc_dir.is_dir()
        for sound_dir in [loc_dir / "sound"] if sound_dir.exists()
        for p in sound_dir.rglob("*") if p.is_file() and p.suffix.lower() in (".wav", ".mp3")
    ]

    if audio_files:
        workers = min(os.cpu_count() or 4, 16)
        print(f"-> Converting {len(audio_files)} audio files in parallel using {workers} workers...", flush=True)
        with ThreadPoolExecutor(max_workers=workers) as ex:
            list(ex.map(convert_audio, audio_files))
        print("-> Audio conversion finished!", flush=True)


if __name__ == "__main__":
    main()
