# aowow-docker

Dockerized setup for **AoWoW** (AzerothCore Database Viewer) running on **PHP 8.4 + Apache**, paired with an automated **MPQExtractor + FFmpeg** tool container for client assets and audio conversion.

## Features

- **PHP 8.4 + Apache:** Preconfigured with `mysqli`, `gd` (FreeType + JPEG), `simplexml`, `xml`, `intl`, `gmp` (optional, for account login), and `mod_rewrite`. Composer dependencies are installed automatically during the image build into `includes/libs/`.
- **Persistent Docker Volume (`aowow_data`):** Keeps generated configuration, icons, zone maps, datasets, and audio files intact across restarts and updates. When you update the AoWoW container, its entrypoint syncs new application code into `aowow_data` without overwriting your `config`, `cache`, `datasets`, `setup/mpqdata`, or user-generated `static` files.
- **All-in-One MPQ & Audio Tool Container (`mpq-extractor`):** Compiles `MPQExtractor` from source, auto-detects all installed client locales (for example `enUS`, `enGB`, `deDE`, `frFR`), and extracts DBC/Interface/Sound files in the proper base → expansion → patch order. Extracted filenames are normalized to lowercase, and audio files are converted in parallel with `ffmpeg` (up to 16 workers).
- **Seamless AzerothCore Network Integration:** Joins your existing AzerothCore Docker network (`AC_DOCKER_NETWORK`), where `ac-database` is the AzerothCore MySQL container that also hosts the AoWoW database, so AoWoW connects to it directly.
- **Automatic / interactive setup:** If database credentials are present in `.env`, the entrypoint creates `config/config.php` on first start. Run `docker exec -it aowow aowow-setup` to prompt for anything missing, import the AoWoW SQL schema, configure site URLs and detected locales, and run `--sql`, `--build`, and `--update` in the correct order.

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
Look for the network ending in `_ac-network` (e.g. `wow-server-playerbots_ac-network`). Update `.env` with:
- `AC_DOCKER_NETWORK`: the network found above (e.g. `wow-server-playerbots_ac-network`).
- `WOW_DATA_DIR`: the path to your WoW 3.3.5a `Data` directory on the host. Quote the value if the path contains spaces.
- `AOWOW_BIND_IP`: the host address to publish on. It defaults to `127.0.0.1` for local-only access; set it to `0.0.0.0` to allow access from your LAN.
- `AOWOW_PORT`: the host port (default `81`).
- `DB_HOST`, `DB_PORT`, `DB_USER`, `DB_PASS`: shared database defaults. Leave `DB_USER` / `DB_PASS` empty to be prompted by `aowow-setup`.
- Optional `DB_<AOWOW|WORLD|AUTH|CHAR>_*` overrides if a database lives on another server. See [Database environment variables](#database-environment-variables).

### 2. Build & Start AoWoW
```bash
docker compose up -d --build
```
During the image build, Composer dependencies are installed automatically into `includes/libs/`, so no manual `composer install` step is required.

### 3. Extract Client MPQ Data & Convert Audio
Run the one-shot tool container (this extracts DBCs, icons, maps, and converts audio files in parallel). You can limit extraction to specific client locales with `MPQ_LOCALES` (comma- or space-separated, case-insensitive, for example `enUS,deDE`). If unset or empty, all locales detected in `WOW_DATA_DIR` are extracted. If an English locale (`enUS`/`enGB`) is selected, it becomes the primary locale (`enUS` preferred); otherwise the first selected locale is primary. The primary locale receives the full `Interface` extraction, while the other selected locales receive the shared DBC/Sound files plus `GlobalStrings` and `WorldMap`.

```bash
# Extract all detected locales
docker compose --profile tools run --rm mpq-extractor

# Extract only selected locales
MPQ_LOCALES="enUS,deDE" docker compose --profile tools run --rm mpq-extractor
```

### 4. (Recommended) Enable Temporary MySQL Setup Turbo
The AoWoW setup imports large SQL dumps. To speed up the initial import, temporarily relax the durability settings on `ac-database`. Because that container is shared with your AzerothCore server, **stop `ac-worldserver` first** so the database is idle during the turbo window:

```bash
docker stop ac-worldserver
docker exec -it ac-database mysql -uroot -p -e "
  SET GLOBAL innodb_flush_log_at_trx_commit = 0;
  SET GLOBAL sync_binlog = 0;
"
```

`-p` prompts for the MySQL password interactively; replace `root` with your admin user if it differs.

#### Impact & Reset
- **Impact:** These settings affect every database on the shared `ac-database` container (`acore_world`, `acore_characters`, `acore_auth`, and AoWoW), not just AoWoW. They trade crash safety (ACID durability on a sudden power loss) for maximum disk write throughput, so keep the window short and leave `ac-worldserver` stopped until the settings are restored.
- **Why this is acceptable during setup:** The initial AoWoW import writes to a fresh database that can simply be re-run if interrupted, and `SET GLOBAL` changes are non-persistent.
- **Note:** `innodb_doublewrite` was removed from this runtime command because it is not dynamically settable in MySQL 8.4. Configure it in the MySQL server configuration if you really need it.
- **Resetting after setup:** Once setup finishes, restore the safe durability defaults with the command below. Alternatively, simply restart the database container with `docker restart ac-database`. Then start `ac-worldserver` again:

```bash
docker exec -it ac-database mysql -uroot -p -e "
  SET GLOBAL innodb_flush_log_at_trx_commit = 1;
  SET GLOBAL sync_binlog = 1;
"
docker start ac-worldserver
```

### 5. Run the AoWoW Setup Helper
```bash
docker exec -it aowow aowow-setup
```

### Optional: One-command host setup flow (`./setup.sh`)
If you prefer a single host-side flow, use `./setup.sh` from an interactive terminal. It:
- reads `.env` (and exits with clear instructions if `.env` is missing or unreadable),
- ensures `WOW_DATA_DIR` is set, then ensures the `aowow` service is running (`docker compose up -d aowow` if needed),
- checks for extracted locale folders in `/var/www/html/setup/mpqdata` inside the container,
- prompts you to choose locales to extract when no extracted locale folders are found (or when `--extract` is passed), validating selections against locales detected in `WOW_DATA_DIR` and re-prompting on invalid entries,
- runs `MPQ_LOCALES=<validated> docker compose --profile tools run --rm -T mpq-extractor`,
- then runs `docker exec -it aowow aowow-setup` to complete DB setup/build/update and admin account creation.

`./setup.sh` uses `MPQ_LOCALES` from `.env` (or your shell environment) as the default at the locale prompt. It exits with an error instead of hanging if it is run without a terminal.

```bash
./setup.sh
# Force MPQ extraction prompt even if locale folders already exist
./setup.sh --extract
```
`aowow-setup` resolves each database from `.env` (per-database variables first, then shared `DB_*` defaults) and prompts for any missing credentials. It then:
- writes `config/config.php` safely,
- creates `DB_AOWOW_NAME` (utf8mb4) if needed and imports `setup/sql/01`–`03` (plus `04` when present) when `aowow_config` does not exist,
- sets the site/static URLs and auto-detects extracted locale folders under `setup/mpqdata/`,
- runs `php aowow --sql`, `php aowow --build`, and `php aowow --update`,
- disables maintenance mode, fixes `www-data` permissions, and offers to create an admin account.

If all four database connections have a non-empty user and password (via per-database variables or the shared `DB_USER`/`DB_PASS` fallback), the container entrypoint creates `config/config.php` automatically on first start. You still run `aowow-setup` afterwards to import and build the database.

Create your admin account when prompted (or later with `docker exec -it aowow php aowow --account`) and open **`http://localhost:81`** in your browser.

### Database environment variables
All four databases fall back to the shared values below whenever the corresponding per-database value is empty:

| Shared | Default |
| --- | --- |
| `DB_HOST` | `ac-database` |
| `DB_PORT` | `3306` |
| `DB_USER` | empty (prompts) |
| `DB_PASS` | empty (prompts) |

Override any connection individually to place a database on another host or account:

| Database | Host / port | Credentials | Name default |
| --- | --- | --- | --- |
| AoWoW | `DB_AOWOW_HOST`, `DB_AOWOW_PORT` | `DB_AOWOW_USER`, `DB_AOWOW_PASS` | `DB_AOWOW_NAME=acore_aowow` |
| World | `DB_WORLD_HOST`, `DB_WORLD_PORT` | `DB_WORLD_USER`, `DB_WORLD_PASS` | `DB_WORLD_NAME=acore_world` |
| Auth | `DB_AUTH_HOST`, `DB_AUTH_PORT` | `DB_AUTH_USER`, `DB_AUTH_PASS` | `DB_AUTH_NAME=acore_auth` |
| Characters | `DB_CHAR_HOST`, `DB_CHAR_PORT` | `DB_CHAR_USER`, `DB_CHAR_PASS` | `DB_CHAR_NAME=acore_characters` |

Site URLs can also be set explicitly:
- `AOWOW_SITE_HOST`: site host without scheme (default `localhost:<AOWOW_PORT>`).
- `AOWOW_STATIC_HOST`: static host without scheme (default `localhost:<AOWOW_PORT>/static`).
- `AOWOW_PORT`: host port, also passed into the container for building those defaults.
- `MPQ_LOCALES`: optional comma- or space-separated locale codes (case-insensitive, e.g. `enUS,deDE`). When set, MPQ extraction processes only those locales; when empty, all detected client locales in `WOW_DATA_DIR` are extracted. `./setup.sh` uses this as the default selection when prompting.

### 6. (Recommended) Runtime MySQL Buffer Pool Sizing
The AoWoW database is ~400 MB on top of `acore_world`. If `ac-database` still uses MySQL's default 128 MB buffer pool, uncached item pages have to read from disk repeatedly. Increasing `innodb_buffer_pool_size` to **1 GB** keeps the entire AoWoW dataset in RAM. On MySQL 8+, set it persistently inside the database container:

```bash
docker exec -it ac-database mysql -uroot -p -e "
  SET PERSIST innodb_buffer_pool_size = 1073741824;
"
```

`SET PERSIST` stores the value in `mysqld-auto.cnf`, so it survives a container restart. If you prefer to manage the setting in Compose (or use a MySQL version without `SET PERSIST`), create `docker-compose.override.yml` in your AzerothCore compose directory:

```yaml
services:
  ac-database:
    command: --innodb-buffer-pool-size=1073741824
```

Then recreate the database container with `docker compose up -d ac-database`.

---

## Optional: Using the Pre-Patched Fork (PHP 8.4 + AzerothCore Fixes)
Until the upstream PRs are merged into `azerothcore/aowow`, you can build directly from the combined `all-fixes` branch. Build only the `aowow` service so the separate `mpq-extractor` build does not receive unused build arguments:

```bash
docker compose build aowow \
  --build-arg AOWOW_REPO=https://github.com/psylopterix/aowow.git \
  --build-arg AOWOW_BRANCH=all-fixes
docker compose up -d
```

### Local Development from Source
To work directly on the AoWoW source, clone it into `./aowow-src` and use the development Compose file:

```bash
git clone -b all-fixes https://github.com/psylopterix/aowow.git aowow-src
docker compose -f docker-compose-dev.yml up -d --build
```

This builds `Dockerfile.dev`, bind-mounts `./aowow-src` into the `aowow-dev` service, enables fast OPcache revalidation, and serves the site on `http://localhost:8081` by default (`AOWOW_DEV_PORT`, bound to `AOWOW_BIND_IP`). The development `mpq-extractor` writes client data to `./aowow-src/setup/mpqdata` instead of the `aowow_data` volume. Run the setup helper against the development container with `docker exec -it aowow-dev aowow-setup`; it uses `AOWOW_DEV_PORT` for the default site URLs.

### Reverse Proxy (Traefik)

To run behind Traefik without exposing host ports, copy `docker-compose.override.yml.example` to `docker-compose.override.yml` and set `AOWOW_TRAEFIK_HOST` in `.env` (defaults to `aowow.localhost`).


#### Using HTTPS behind a Reverse Proxy

1. Do **not** include `http://` or `https://` in `AOWOW_SITE_HOST` / `AOWOW_STATIC_HOST` (AoWoW prepends the scheme automatically). Use hostnames only, e.g.:
   ```env
   AOWOW_SITE_HOST=aowow.localhost
   AOWOW_STATIC_HOST=aowow.localhost/static
   ```
2. If AoWoW was already initialized earlier, update the existing database values in `aowow_config` as well and restart the container:
   ```sql
   UPDATE aowow_config SET value='aowow.localhost' WHERE `key`='SITE_HOST';
   UPDATE aowow_config SET value='aowow.localhost/static' WHERE `key`='STATIC_HOST';
   ```
   *(Replace `aowow.localhost` with your public domain if applicable.)*
