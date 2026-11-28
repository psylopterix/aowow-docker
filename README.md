# aowow-docker

Dockerized setup for **AoWoW** (AzerothCore Database Viewer) running on **PHP 8.4 + Apache**, paired with an automated, multi-core **MPQExtractor + FFmpeg** tool container for client assets and audio conversion.

## Features
- **PHP 8.4 + Apache:** Preconfigured with `mysqli`, `gd` (FreeType + JPEG), `simplexml`, `xml`, and `mod_rewrite`.
- **Persistent Docker Volume (`aowow_data`):** Keeps generated configuration, icons, zone maps, datasets, and audio files intact across container restarts and updates.
- **All-in-One MPQ & Audio Tool Container (`mpq-extractor`):** Compiles `MPQExtractor` from source, extracts required DBC/Interface/Sound files in proper patch order, normalizes filenames to lowercase, and converts `.wav`/`.mp3` audio files in parallel across all CPU cores using `ffmpeg`.
- **Seamless AzerothCore Network Integration:** Connects directly to your existing AzerothCore Docker network (`ac-database`).

---

## Quick Start

### 1. Clone & Configure
```bash
git clone https://github.com/psylopterix/aowow-docker.git
cd aowow-docker
cp .env.example .env
```

Find your AzerothCore Docker network name:
```bash
docker network ls
```
Look for the network ending in `_ac-network` (e.g. `wow-server-playerbots_ac-network`).  
Update `.env` with your `AC_DOCKER_NETWORK` (e.g. `wow-server-playerbots_ac-network`) and `WOW_DATA_DIR` (path to your WoW 3.3.5a `Data` directory).

### 2. Build & Start AoWoW
```bash
docker compose up -d --build
```

### 3. Extract Client MPQ Data & Convert Audio
Run the one-shot tool container (this extracts DBCs, icons, maps, and converts audio files in parallel):
```bash
docker compose --profile tools run --rm mpq-extractor
```

### 4. (Recommended) Enable Temporary MySQL Setup Turbo
To speed up the initial SQL import on `ac-database`, temporarily adjust your MySQL settings using your root credentials (replace `root` and `password` with your actual admin values):

```bash
docker exec ac-database mysql -uroot -ppassword -e "
  SET GLOBAL innodb_flush_log_at_trx_commit = 0;
  SET GLOBAL sync_binlog = 0;
  SET GLOBAL innodb_doublewrite = 0;
"
```

#### Impacts & Reset
- **Impact:** Temporarily trades crash safety (ACID durability on sudden power loss) for maximum disk write throughput.
- **Why this is safe during setup:** Because this is an initial database import into a fresh AoWoW database (which can simply be restarted if interrupted) and `SET GLOBAL` changes are non-persistent, there is no long-term risk to your existing `acore_world`, `acore_characters`, or `acore_auth` databases.
- **Resetting after setup:** Once `--setup` finishes, restore safe MySQL durability defaults either by running the reset command below **or** simply restarting the database container (`docker restart ac-database`):

```bash
docker exec ac-database mysql -uroot -ppassword -e "
  SET GLOBAL innodb_flush_log_at_trx_commit = 1;
  SET GLOBAL sync_binlog = 1;
  SET GLOBAL innodb_doublewrite = 1;
"
```

### 5. Run the Interactive AoWoW Setup
```bash
docker exec -it aowow php aowow --setup
```
- For **Web Server Host** (`SITE_HOST`): enter `localhost:81` (or your `AOWOW_PORT`).
- For **Static Content Host** (`STATIC_HOST`): enter `localhost:81/static`.
- When prompted that `http://localhost:81/robots.txt` cannot be accessed from inside the container, press **`c`** (*continue anyway*).

Create your admin account when prompted and open **`http://localhost:81`** in your browser.

### 6. (Recommended) Runtime MySQL Buffer Pool Sizing
The AoWoW database is ~400 MB on top of `acore_world`. If `ac-database` still uses MySQL's default 128 MB buffer pool, uncached item pages have to read from disk repeatedly. Increasing `innodb_buffer_pool_size` to **1 GB** keeps the entire AoWoW dataset in RAM:

```bash
docker exec ac-database mysql -uroot -ppassword -e "
  SET GLOBAL innodb_buffer_pool_size = 1073741824;
"
```
*(For persistence across `ac-database` restarts, add `--innodb-buffer-pool-size=1073741824` to your `ac-database` service command in AzerothCore's `docker-compose.yml`.)*

---

## Optional: Using the Pre-Patched Fork (PHP 8.4 + AzerothCore Fixes)
Until the upstream PRs are merged into `azerothcore/aowow`, you can build directly from the combined `all-fixes` branch:
```bash
docker compose build --build-arg AOWOW_REPO=https://github.com/psylopterix/aowow.git --build-arg AOWOW_BRANCH=all-fixes
docker compose up -d
```
