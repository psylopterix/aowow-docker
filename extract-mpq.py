import os
import pathlib
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

WOW = pathlib.Path("/wow-data")
BASE_OUT = pathlib.Path(os.environ.get("MPQ_OUT_DIR", "/mpqdata"))

KNOWN_LOCALES = [
    "enus", "engb", "dede", "frfr", "eses", "esmx",
    "ruru", "kokr", "zhcn", "zhtw", "ptbr", "ptpt", "itit"
]


def find_ci(base: pathlib.Path, name: str):
    if not base.exists() or not base.is_dir():
        return None
    for p in base.iterdir():
        if p.name.lower() == name.lower():
            return p
    return None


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
    if p.suffix == ".wav":
        cmd = ["ffmpeg", "-loglevel", "error", "-y", "-i", str(p), "-acodec", "libvorbis", "-f", "ogg", str(out)]
    else:
        cmd = ["ffmpeg", "-loglevel", "error", "-y", "-i", str(p), "-acodec", "libmp3lame", "-f", "mp3", str(out)]
    res = subprocess.run(cmd, check=False)
    if res.returncode != 0 or not out.exists():
        raise RuntimeError(f"ffmpeg failed on {p} (exit code {res.returncode})")
    p.unlink()


def main():
    if not WOW.exists() or not any(WOW.iterdir()):
        print(f"ERROR: {WOW} is empty or does not exist. Check WOW_DATA_DIR in your .env file.", file=sys.stderr)
        sys.exit(1)

    detected_locales = []
    for entry in sorted(WOW.iterdir(), key=lambda x: x.name.lower()):
        if entry.is_dir() and entry.name.lower() in KNOWN_LOCALES:
            detected_locales.append(entry.name)

    if not detected_locales:
        print(f"ERROR: No WoW locale directories (e.g. enUS, enGB, deDE) found in {WOW}.", file=sys.stderr)
        sys.exit(1)

    print(f"-> Detected client locales: {', '.join(detected_locales)}", flush=True)

    # AoWoW stores both enUS and enGB client files under setup/mpqdata/enus
    primary_loc = next((l for l in detected_locales if l.lower() in ("enus", "engb")), detected_locales[0])
    primary_out = BASE_OUT / ("enus" if primary_loc.lower() in ("enus", "engb") else primary_loc.lower())

    base_archives = [
        "common.mpq", "common-2.mpq", "expansion.mpq", "lichking.mpq",
        "patch.mpq", "patch-2.mpq", "patch-3.mpq"
    ]
    full_patterns = [r"DBFilesClient\*", r"Interface\*", r"Sound\*"]
    loc_patterns = [r"DBFilesClient\*", r"Interface\FrameXML\GlobalStrings.lua", r"Interface\WorldMap\*", r"Sound\*"]

    if run_extract(".", base_archives, primary_out, full_patterns) == 0:
        print(f"ERROR: No base MPQ archives (common.mpq, etc.) found in {WOW}.", file=sys.stderr)
        sys.exit(1)

    for loc in detected_locales:
        out_dir = BASE_OUT / ("enus" if loc.lower() in ("enus", "engb") else loc.lower())
        patterns = full_patterns if loc == primary_loc else loc_patterns
        run_extract(loc, locale_archives(loc), out_dir, patterns)

    audio_files = [
        p for loc_dir in BASE_OUT.iterdir() if loc_dir.is_dir()
        for sound_dir in [loc_dir / "sound"] if sound_dir.exists()
        for p in sound_dir.rglob("*") if p.is_file() and p.suffix in (".wav", ".mp3")
    ]

    if audio_files:
        workers = min(os.cpu_count() or 4, 16)
        print(f"-> Converting {len(audio_files)} audio files in parallel using {workers} workers...", flush=True)
        with ThreadPoolExecutor(max_workers=workers) as ex:
            list(ex.map(convert_audio, audio_files))
        print("-> Audio conversion finished!", flush=True)


if __name__ == "__main__":
    main()
