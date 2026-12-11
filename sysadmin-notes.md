# Dokumentasi Konfigurasi Sistem

## 1. Apache dan CGI
- Menginstal Apache2.
- Mengaktifkan modul CGI menggunakan a2enmod cgid.
- Membuat script hello.cgi.
- Mengatur izin eksekusi script.
- Menguji CGI melalui browser.

## 2. User dan Permission
- Membuat user pipeline.
- Membuat grup pipeline-share.
- Menambahkan user pipeline dan www-data ke grup.
- Membuat direktori scripts, data, dan logs.
- Mengatur permission direktori menggunakan chmod.

## 3. Backup
- Menginstal SSH dan rsync.
- Membuat SSH key untuk user pipeline.
- Menguji koneksi SSH.
- Melakukan pengujian backup menggunakan rsync.

## 4. Cron dan Resource Monitoring
- Menginstal dan mengaktifkan layanan Cron.
- Membuat script resource-log.sh.
- Mengatur Cron untuk menjalankan script setiap 15 menit.
- Menyimpan hasil monitoring ke resource.log.
