# Mini Project Mata Kuliah Workshop Sistem Operasi dan Jaringan - Tim 8
## "End-to-End Automated Data Pipeline & Self-Hosted Data Portal"
### Website Peta Waktu Matahari Terbit/Terbenam
Repositori untuk Mini Project Mata Kuliah Workshop Sistem Operasi dan Jaringan Program Studi Sains Data Terapan PENS.
Anggota:
1. Alvin (1 SDT B)
2. Elfa (1 SDT B)

# 1. Gambaran Umum

Sistem ini mengambil waktu matahari terbit (*sunrise*) dan matahari terbenam (*sunset*) dari SunriseSunset.io API berdasarkan jadwal, membersihkan data tersebut menjadi file CSV, membangun dashboard HTML statis dari file tersebut, serta menyediakan peta interaktif yang menampilkan waktu matahari terbit dan terbenam untuk titik mana pun di Bumi ketika pengguna mengeklik peta. Sistem berjalan pada virtual machine Debian dengan antarmuka CLI dan Apache2. Seluruh tahapan diimplementasikan menggunakan skrip Bash.

- **Sumber data:** https://api.sunrisesunset.io/json. Atribusi "Powered by SunriseSunset.io" ditampilkan pada halaman web.
- **Alur terjadwal:** `cron` menjalankan `run_pipeline.sh` setiap 30 menit untuk lokasi default (Surabaya, -7.2575, 112.7521, Asia/Jakarta). Skrip ini mengambil dan mentransformasikan data, mengumpulkan log Apache, menghitung statistik, serta membangun ulang dashboard.
- **Alur berdasarkan permintaan (*on-demand*):** Halaman peta memanggil `lookuptimes.cgi`, yang meneruskan nilai lintang dan bujur yang telah divalidasi ke `lookuptimes_worker.sh`. Worker tersebut menjalankan skrip pengambilan dan transformasi data yang sama, kemudian mengembalikan satu baris JSON.
- **Pemeliharaan sistem:** `backup.sh` menyalin direktori `data/clean/` ke pengguna khusus pencadangan pada pukul 02.00, sedangkan `archive.sh` mengompresi data mentah lama pada pukul 02.30.
- **Deployment:** Push Git ke branch `main` memicu hook `post-merge` pada server, yang menjalankan `deploy.sh` dan kemudian pipeline.

Respons HTTP 200 dari API tidak serta-merta menandakan keberhasilan. Skrip juga memeriksa field `status` pada respons. Di wilayah kutub, nilai matahari terbit dan matahari terbenam dapat bernilai `null`. Kondisi ini dicatat pada kolom `sun_status` dengan nilai `normal`, `midnight_sun`, atau `polar_night`.

# 2. Direktori, Pengguna, dan Hak Akses

Sesuai persyaratan tugas, hanya pengguna khusus `pipeline` yang dapat menjalankan skrip serta menulis ke direktori `data/` dan `logs/`. Pengguna Apache, yaitu `www-data`, tidak memiliki izin untuk membaca maupun menulis ke kedua direktori tersebut.

## Struktur direktori dan kepemilikan

| Path | Pemilik / Mode | Isi |
|---|---|---|
| `/home/pipeline/minipro_pipeline` | `pipeline`, `750` | Clone repositori Git yang berisi seluruh skrip, `config/`, `web/`, `hooks/`, dan `crontab/`. |
| `data/raw/<date>/` | `pipeline` | JSON mentah dari API dan hasil ekstraksi log Apache mentah. Data ini tidak pernah dimasukkan ke Git. |
| `data/clean/<date>/` | `pipeline` | `sunrise_core.csv`, `sunrise_full.csv`, dan CSV access log. |
| `data/clean/stats_latest.txt` | `pipeline` | Statistik berformat `key=value` untuk dashboard. |
| `logs/` | `pipeline` | `pipeline.log`, `runs.csv`, `last_run.status`, dan `cron.log`. |
| `/var/www/webhtml/dashboard` (`WEB_ROOT = DEPLOY_DIR`) | `pipeline`, `755` | `dashboard.html`, `downloads/`, halaman peta `index.html`, dan `vendor/leaflet/`. Seluruh konten ini bersifat publik. |
| `/var/www/webhtml` | `root` | Apache `DocumentRoot` yang ditetapkan melalui virtual host `web.conf`. Direktori dashboard berada di dalamnya. |
| `/usr/lib/cgi-bin/lookuptimes.cgi` | `root`, `755` | Entry point CGI yang dijalankan Apache sebagai `www-data`. |
| `/etc/sudoers.d/minipro` | `root`, `440` | Satu aturan `sudo`, sebagaimana dijelaskan di bawah. |
| `/home/minibackup/minipro` | `minibackup` | Direktori tujuan pencadangan. |

**Penting:** Apache `DocumentRoot` adalah `/var/www/webhtml`, yang ditetapkan melalui virtual host `web.conf`, bukan `/var/www/html`.

## Pengguna sistem

- `pipeline` menjalankan `cron`, seluruh skrip, dan clone repositori Git pada server.
- `www-data` menjalankan Apache dan CGI. Pengguna ini mengakses pipeline melalui satu aturan `sudo`:

  ```text
  www-data ALL=(pipeline) NOPASSWD: /home/pipeline/minipro_pipeline/lookuptimes_worker.sh
  ```

- `minibackup` menerima pencadangan malam melalui SSH. Nama pengguna `backup` tidak digunakan karena Debian telah memiliki pengguna sistem dengan nama tersebut.
- `pipeline` juga tergabung dalam grup `adm` agar dapat membaca `/var/log/apache2/access.log`, yang dimiliki oleh `root:adm` dengan mode `640`.

## Aturan keamanan

- Repositori Git berada di luar Apache document root sehingga data mentah, log, dan key tidak disajikan melalui web server.
- `.gitignore` mengecualikan `data/`, `logs/`, `*.log`, `*.key`, `.env`, `web_out/`, `config/local.conf`, dan `id_*`.
- Tidak ada key, token, atau password yang disimpan di Git. Private SSH key disimpan di `~/.ssh`, sedangkan backup key dibatasi menggunakan opsi `from="127.0.0.1,::1",restrict`.
- CGI hanya menerima metode `GET`, dengan query string maksimal 80 karakter serta tepat satu parameter numerik `lat` dan satu parameter numerik `lng`. Tidak ada input yang diteruskan ke `eval`; worker memvalidasi kembali nilai numerik tersebut.

# 3. Konfigurasi

Pengaturan disimpan dalam dua file agar perubahan konfigurasi tidak mengharuskan pengeditan skrip.

- `config/pipeline.conf` disimpan dalam Git dan berisi nilai default bersama. Baris pertamanya memuat `config/local.conf` jika file tersebut tersedia, sehingga konfigurasi spesifik mesin akan diprioritaskan.
- `config/local.conf` tidak dilacak oleh Git (*untracked*) dan dibuat oleh `setup_pipeline.sh`. File ini menyimpan path dan target pencadangan khusus untuk mesin terkait.

Karena `local.conf` menggunakan assignment biasa, variabel lingkungan (*environment variable*) tidak dapat menimpa nilai yang telah ditetapkan di dalamnya. Untuk pengujian, arahkan skrip ke file konfigurasi lain menggunakan `CONFIG_FILE`:

```bash
CONFIG_FILE=/path/to/test.conf ./script.sh
```

## Referensi konfigurasi

| Pengaturan | Nilai default | Digunakan oleh |
|---|---|---|
| `LOCATION_NAME`, `LAT`, `LNG`, `TZNAME` | `Surabaya`, `-7.2575`, `112.7521`, `Asia/Jakarta` | `run_pipeline.sh`, `check_fetch_api.sh` |
| `API_HOST`, `API_BASE` | `api.sunrisesunset.io`, `https://api.sunrisesunset.io/json` | `check_fetch_api.sh` |
| `OPTIONAL_STAGES` | `collect_logs.sh stats.sh gen_dashboard.sh` | `run_pipeline.sh` |
| `WEB_ROOT` | `/var/www/webhtml/dashboard` (ditetapkan dalam `local.conf`) | `gen_dashboard.sh` |
| `DEPLOY_DIR` | Sama dengan `WEB_ROOT` | `deploy.sh` |
| `STALE_MIN` | 90 menit | `gen_dashboard.sh` (indikator stale pada dashboard) |
| `ACCESS_LOG` | `/var/log/apache2/access.log` | `collect_logs.sh` |
| `BACKUP_TARGET` | `minibackup@localhost:/home/minibackup/minipro/` | `backup.sh` |
| `BACKUP_KEY` | `/home/pipeline/.ssh/id_ed25519_backup` | `backup.sh` |

Setiap skrip juga menggunakan konvensi yang sama:

- `set -u` dan `set -o pipefail`.
- Nilai `PATH` yang ditetapkan secara eksplisit.
- `LC_ALL=C`.
- `BASE_DIR` yang secara default menunjuk ke direktori tempat skrip berada.
- Fungsi `log()` yang menulis pesan berformat `YYYY-MM-DD HH:MM:SS [LEVEL] script: message` ke `logs/pipeline.log` dan `stderr`.

File ditulis menggunakan nama sementara, kemudian dipindahkan ke lokasi akhirnya. Dengan demikian, file yang belum selesai ditulis tidak akan dipublikasikan.

Dashboard memiliki blok `SETTINGS` tersendiri yang mencakup `TITLE`, `MAP_URL`, `DL_DAYS`, `RUNS_SHOWN`, `CARDS`, dan `LATEST_FIELDS`. Halaman peta memiliki blok `CONFIG` yang mencakup `apiUrl`, pin dan zoom default, serta pesan yang ditampilkan kepada pengguna.

# 4. Referensi Skrip

Seluruh skrip berada di direktori utama proyek dan dijalankan oleh pengguna `pipeline`. CGI dijalankan oleh `www-data` dan meneruskan permintaan ke worker. Kode keluar (*exit codes*) dijelaskan pada Bagian 5.

## Daftar skrip

| Skrip | Fungsi | Penggunaan |
|---|---|---|
| `check_fetch_api.sh` | Memeriksa DNS, ping, dan port 443, kemudian memanggil API menggunakan `curl`. Menolak respons non-200, JSON yang tidak valid, serta status API selain `OK`. JSON mentah disimpan di `data/raw/<date>/`. Parameter zona waktu otomatis tidak disertakan agar API dapat mendeteksinya sendiri. | `./check_fetch_api.sh` (default), `--check-only`, atau `<label> <lat> <lng> <timezone>` |
| `transformscript.sh` | Mengubah satu file JSON mentah menjadi satu baris CSV di `sunrise_core.csv` (13 kolom) dan `sunrise_full.csv`. Data duplikat berdasarkan kombinasi tanggal, lintang, dan bujur akan dilewati. | `./transformscript.sh <raw_json> <label> <lat> <lng>` |
| `run_pipeline.sh` | Menjalankan seluruh pipeline dengan penguncian `flock`: pengambilan data, transformasi, kemudian setiap skrip dalam `OPTIONAL_STAGES`. Kegagalan tahap opsional menandai proses sebagai `DEGRADED`, sedangkan tahap yang tidak tersedia akan dilewati. Menulis `logs/last_run.status` dan satu baris ke `logs/runs.csv`. Menjalankan `log_resources.sh start` dan `log_resources.sh end` jika skrip tersebut tersedia. | `./run_pipeline.sh` atau `<label> <lat> <lng> <timezone>` |
| `log_resources.sh` | Menambahkan satu baris CSV ke `logs/resources.log` berisi waktu, label, beban rata-rata (`/proc/loadavg`), memori (`free -m`), penggunaan disk (`df`), dan jumlah proses (`ps -e`). Kegagalan skrip ini tidak menggagalkan pipeline. | `./log_resources.sh start` atau `./log_resources.sh end` |
| `collect_logs.sh` | Mengekstrak baris Apache access log untuk satu hari ke file CSV mentah dan bersih. Tidak adanya permintaan pada hari tersebut bukan merupakan kesalahan. | `./collect_logs.sh [YYYY-MM-DD]` |
| `stats.sh` | Membaca seluruh file `sunrise_core.csv` dan `logs/runs.csv`, kemudian menulis `data/clean/stats_latest.txt` yang berisi 19 baris `key=value`, seperti `lookups_total`, `day_hours_max`, dan `runs_ok`. | `./stats.sh` |
| `gen_dashboard.sh` | Membuat `dashboard.html` yang hanya menggunakan HTML dan CSS. Dashboard menampilkan indikator kesehatan sistem, kartu ringkasan, lookup terbaru, 10 eksekusi terakhir, serta tautan unduhan CSV untuk tujuh hari terakhir. Seluruh nilai di-escape untuk HTML. | `./gen_dashboard.sh` |
| `lookuptimes_worker.sh` | Memvalidasi lintang dan bujur, membulatkan keduanya hingga empat angka desimal, menggunakan kembali hasil pada hari yang sama jika tersedia, atau mengambil dan mentransformasikan data baru. Menghasilkan satu baris JSON `{ok, cached, saved, summary, full}` atau `{ok:false, error}`. | `./lookuptimes_worker.sh <lat> <lng>` |
| `lookuptimes.cgi` | Entry point Apache. Hanya menerima `GET`, mem-parsing query string secara ketat, menjalankan worker melalui `sudo -n -u pipeline` dengan batas waktu 75 detik, dan memetakan hasilnya ke status HTTP. | `/cgi-bin/lookuptimes.cgi?lat=<lat>&lng=<lng>` |
| `backup.sh` | Menjalankan `rsync -az --partial` untuk menyalin `data/clean/` ke `BACKUP_TARGET` melalui SSH key. Tidak menggunakan `--delete` dan berjalan dengan penguncian. | `./backup.sh` |
| `archive.sh` | Mengemas data mentah yang lebih lama dari N hari menjadi `.tar.gz`, memverifikasi arsip menggunakan `tar -tzf`, dan hanya menghapus file mentah setelah verifikasi berhasil. CSV bersih tetap dipertahankan. | `./archive.sh [--days N] [--dry-run]` (default: 7 hari) |
| `deploy.sh` | Menyalin `web/` ke `DEPLOY_DIR` menggunakan `rsync` dan memberikan peringatan jika CGI yang terpasang berbeda dari salinan dalam repositori. | `./deploy.sh` |
| `hooks/post-merge` | Git hook yang hanya aktif pada branch `main`. Menjalankan `deploy.sh`, kemudian `run_pipeline.sh`. Selalu keluar dengan kode 0 agar tidak pernah menggagalkan `git pull`. | Otomatis setelah `git pull` atau `git merge` |
| `install_hooks.sh` | Membuat symbolic link relatif dari `hooks/` ke `.git/hooks/`. | `./install_hooks.sh` |
| `setup_pipeline.sh` | Dijalankan sekali sebagai `root`. Membuat pengguna, melakukan clone repositori, membuat `data/` dan `logs/`, mengatur permission, menulis `config/local.conf`, memasang aturan `sudoers`, CGI, dan SSH key, lalu menjalankan pemeriksaan mandiri (*self-check*), termasuk memastikan `www-data` tidak dapat membaca atau menulis `data/`. | `su -c './setup_pipeline.sh --dry-run'`, kemudian `su -c './setup_pipeline.sh'` |

## Kolom data

`sunrise_core.csv` memiliki 13 kolom:

```text
date, location, lat, lng, timezone, utc_offset_min, sunrise, sunset, dawn, dusk, day_length_sec, sun_status, api_status
```

# 5. Kode Keluar dan Kode Status Lainnya

Setiap skrip mendokumentasikan kode keluarnya dalam komentar header. Kode `0` selalu berarti berhasil. Kode `20` dan seterusnya pada lookup worker dipilih agar tidak tertukar dengan kegagalan `sudo` itu sendiri, yang menggunakan kode `1`.

Untuk melihat kode keluar perintah terakhir, jalankan:

```bash
echo $?
```

## Kode keluar setiap skrip

| Skrip | Kode keluar dan artinya |
|---|---|
| `check_fetch_api.sh` | `0`: data tersimpan atau `--check-only` berhasil; `1`: argumen atau konfigurasi salah; `2`: pemeriksaan jaringan gagal; `3`: `curl` gagal atau status HTTP bukan 200; `4`: respons bukan JSON valid; `5`: status API bukan `OK`; `6`: file tidak dapat ditulis. |
| `transformscript.sh` | `0`: baris berhasil ditulis atau duplikat dilewati; `1`: argumen salah, termasuk lintang/bujur di luar rentang; `2`: file tidak ditemukan atau JSON tidak valid; `3`: status API bukan `OK`; `4`: output tidak dapat ditulis. |
| `run_pipeline.sh` | `0`: eksekusi selesai dengan status `OK` atau `DEGRADED`; `1`: argumen atau konfigurasi salah; `10`: tahap pengambilan data gagal; `11`: tahap transformasi gagal; `12`: eksekusi lain sedang berlangsung. |
| `log_resources.sh` | `0`: selalu. Masalah hanya dilaporkan melalui `stderr`. |
| `collect_logs.sh` | `0`: berhasil, termasuk ketika tidak ada permintaan pada hari tersebut; `1`: argumen atau tanggal salah; `2`: access log tidak tersedia atau tidak dapat dibaca (tambahkan `pipeline` ke grup `adm`); `3`: folder atau file keluaran tidak dapat dibuat. |
| `stats.sh` | `0`: berhasil. Jika belum ada data, jumlah akan bernilai nol dan peringatan `WARN` dicatat; `4`: file output tidak dapat ditulis. |
| `gen_dashboard.sh` | `0`: berhasil; `4`: tidak dapat menulis ke `WEB_ROOT`. |
| `lookuptimes_worker.sh` | `0`: berhasil; `20`: input tidak valid; `21`: jaringan tidak tersedia; `22`: API atau pengambilan data gagal; `23`: kesalahan internal. |
| `lookuptimes.cgi` | Selalu keluar dengan kode `0`; kesalahan dilaporkan melalui status HTTP di bawah. |
| `backup.sh` | `0`: berhasil; `1`: konfigurasi salah, tool atau key tidak tersedia; `2`: `rsync` gagal; `3`: target tidak dapat dijangkau atau tidak dapat ditulis. |
| `archive.sh` | `0`: berhasil, termasuk ketika tidak ada data untuk diarsipkan; `1`: argumen salah; `4`: setidaknya satu arsip gagal atau tidak lolos verifikasi, tetapi arsip lainnya tetap diproses; `5`: proses pengarsipan lain sedang berjalan. |
| `deploy.sh` | `0`: berhasil; `1`: direktori `web/` tidak ditemukan; `4`: penyalinan gagal karena target tidak tersedia atau tidak dapat ditulisi. |
| `hooks/post-merge` | `0`: selalu. |
| `install_hooks.sh` | `0`: berhasil; `1`: bukan di dalam clone Git atau direktori `hooks/` tidak ditemukan. |
| `setup_pipeline.sh` | `0`: seluruh pemeriksaan berhasil; `1`: pemeriksaan gagal (lihat baris `FAIL`); `2`: tidak dapat dijalankan karena bukan `root` atau terdapat tool yang tidak tersedia. |

## Status HTTP yang dikembalikan CGI

| Status HTTP | Arti | Kode keluar worker |
|---|---|---|
| `200` | JSON hasil berhasil dikembalikan. | `0` |
| `400` | `lat` atau `lng` tidak valid/tidak tersedia, query terlalu panjang, parameter berulang, atau parameter tidak dikenal. | `20` |
| `405` | Metode yang digunakan bukan `GET`. | Tidak ada |
| `502` | API gagal atau mengembalikan kesalahan. | `22` |
| `503` | Server tidak memiliki konektivitas jaringan. | `21` |
| `504` | Worker berjalan lebih dari 75 detik. | Timeout |
| `500` | Kesalahan internal, atau worker tidak berjalan (misalnya `sudo` menolak permintaan) dan tidak mengembalikan JSON. | `23` |

## Nilai status lainnya

- **Hasil eksekusi** pada `logs/last_run.status`:
  - `OK`: eksekusi berhasil.
  - `DEGRADED`: tahap wajib berhasil, tetapi tahap opsional gagal.
  - `FAIL`: tahap wajib gagal.

  Banner dashboard menampilkan `ok`, `degraded`, `fail`, `stale` (tidak ada eksekusi selama lebih dari `STALE_MIN` menit), atau `unknown` (file status belum tersedia).

- **Level log** dalam `logs/pipeline.log`: `INFO`, `WARN`, dan `ERROR`.
- **`sun_status`** pada CSV: `normal`, `midnight_sun`, atau `polar_night`.
- **`api_status`** merupakan nilai field `status` dari respons API.

# 6. Setup, Penjadwalan, dan Deployment

## Setup pertama kali pada server

Setup berikut dijalankan satu kali sebagai `root`. Server memerlukan paket `apache2`, `openssh-server`, `rsync`, `jq`, `curl`, `cron`, dan `git`.

1. **Pratinjau perubahan** sebelum menerapkan konfigurasi:

   ```bash
   su -c './setup_pipeline.sh --dry-run'
   ```

2. **Jalankan setup sebenarnya:**

   ```bash
   su -c './setup_pipeline.sh'
   ```

   Skrip membuat pengguna `pipeline` dan `minibackup`, melakukan clone repositori ke `/home/pipeline/minipro_pipeline`, menyiapkan `data/` dan `logs/`, menulis `config/local.conf`, serta memasang aturan `sudoers`, CGI, dan backup key.

3. **Periksa hasil self-check** pada bagian akhir output. Kode keluar harus `0`.

4. **Beralih ke pengguna `pipeline`**, kemudian pasang Git hook dan jadwal `cron`:

   ```bash
   sudo -u pipeline -i
   cd ~/minipro_pipeline
   ./install_hooks.sh
   crontab crontab/pipeline.cron
   crontab -l
   ```

5. **Jalankan pipeline secara manual** dan buka dashboard melalui `http://<VM IP>/dashboard/dashboard.html`:

   ```bash
   ./run_pipeline.sh
   echo $?
   ```

## Jadwal cron

Jadwal disimpan di `crontab/pipeline.cron` dan dijalankan oleh pengguna `pipeline`. Output dicatat di `logs/cron.log`, sedangkan `MAILTO` dikosongkan.

| Waktu | Perintah |
|---|---|
| Setiap 30 menit | `./run_pipeline.sh` |
| Setiap hari pukul 02.00 | `./backup.sh` |
| Setiap hari pukul 02.30 | `./archive.sh` |

Lingkungan eksekusi `cron` sangat terbatas. Oleh karena itu, file jadwal menetapkan `SHELL`, `PATH`, dan `BASE_DIR` secara eksplisit.

## Alur kerja Git

Pengembangan dilakukan pada feature branch, misalnya `feature/cron`, kemudian digabungkan ke `dev` menggunakan:

```bash
git merge --no-ff
```

Setelah pengujian end-to-end selesai, branch `dev` digabungkan ke `main` dan diberi tag versi `v1.0`.

Gunakan `git pull --no-rebase`; riwayat commit tidak pernah di-rebase. Tambahkan file ke staging berdasarkan nama file secara eksplisit, bukan menggunakan `git add ..`.

## Git hook untuk deployment

Pada clone repositori di server, `git pull` pada branch `main` akan memicu `hooks/post-merge`. Hook tidak melakukan apa pun pada branch lain.

Pada branch `main`, hook menjalankan `deploy.sh` untuk memublikasikan isi `web/`, kemudian menjalankan `run_pipeline.sh`. Setiap langkah dicatat dalam log.

Apa pun hasil eksekusinya, hook selalu keluar dengan kode `0`. Dengan demikian, masalah pada pipeline tidak akan menghalangi proses `git pull`.

## Backup dan pengarsipan

`backup.sh` menyinkronkan direktori `data/clean/` ke target berikut:

```text
minibackup@localhost:/home/minibackup/minipro/
```

Proses ini menggunakan SSH key khusus yang dibatasi untuk pengguna tersebut dan koneksi dari `127.0.0.1` serta `::1`.

Secara default, `archive.sh` mempertahankan data mentah selama tujuh hari. File mentah tidak akan dihapus sebelum arsipnya berhasil melewati verifikasi menggunakan `tar -tzf`. Data CSV bersih tetap dipertahankan.
