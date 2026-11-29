# Multi-user + enkripsi ujung ke ujung (rilis publik)

> Status: **rencana / tech debt**, belum dikerjakan. Ditulis 2026-11-29.
> Acuan: Temu (`kikiraihan/lite-mac-os-live-companion`): akun email + password, admin terpisah total dari pengguna,
> pendaftaran terbuka / lewat undangan, kunci E2EE per perangkat di Keychain (`server/internal/app/e2e.go`,
> `Sources/Temu/E2E.swift`).
> Rencana ini mengubah keputusan lama di `keamanan.md` ("tanpa E2E supaya tetap simpel").

## Apakah layak? Ya, dan PasteLAN cocok sekali untuk E2E

- Server PasteLAN sejak awal hanya **perantara**. Isi clipboard hanya di memori, tidak dicari, tidak diproses.
  Tidak ada fitur server yang perlu membaca isi, jadi server bisa sepenuhnya "buta isi".
- Tidak ada berbagi antarpengguna. Satu akun = satu orang = perangkat miliknya sendiri. Kuncinya cukup satu per
  akun, tidak perlu protokol pertemanan seperti Temu.
- Yang hilang kalau E2E: server tidak bisa lagi mengecek jenis gambar dari isinya, dan tidak bisa membuat pratinjau
  notifikasi. Keduanya bisa dipindah ke perangkat (lihat di bawah).
- Catatan jujur: E2E di **PWA lebih lemah** daripada di aplikasi native. Kode JS halaman web dikirim oleh server,
  jadi server yang dibobol bisa menyajikan JS jahat yang mencuri kunci. Aplikasi Mac & Android tidak punya masalah
  ini karena kodenya ditandatangani dan diperbarui lewat rilis. Ini harus ditulis terang di halaman privasi (lihat §5).

## 1. Model akun (meniru Temu)

| | Sekarang | Multi-user |
|---|---|---|
| Pengguna | satu pemilik (implisit) | tabel/berkas `users`: id, email (atau username), hash password, dibuat, nonaktif |
| Admin | `PASTELAN_ADMIN_PASSWORD`, bisa membuat link setup | **operator server**, terpisah total dari pengguna (sesi, cookie `pl_admin`, endpoint). **Tidak bisa** membuat link setup / token untuk pengguna, tidak bisa membaca isi |
| Masuk perangkat | password perangkat bersama / QR / link setup | login akun (email + password) **atau** QR "Tambah perangkat" dari perangkat sendiri yang sudah masuk |
| Riwayat | satu `store` global | satu `store` per pengguna (`map[userID]*store`), long-poll per pengguna |
| Perangkat | `devices.json` | perangkat punya `userId`; semua query/aksi memakai id pemanggil (aturan Temu: `who(r).UserID`) |
| Push | ke semua perangkat | hanya ke perangkat milik pengguna yang sama |

Aturan baru (tambahkan ke `AGENTS.md` saat dikerjakan):

- Admin dan pengguna terpisah total. Tidak ada kolom `isAdmin` di pengguna, tidak ada sesi pengguna yang diterima
  `/api/admin`, dan sebaliknya.
- Setiap akses data memakai id pemanggil. Tes wajib: pengguna A tidak bisa membaca, menghapus, atau long-poll
  riwayat B, tidak bisa mencabut perangkat B, tidak bisa memakai kode pairing B.
- Password dipakai hanya untuk **autentikasi**, bukan untuk membuka kunci E2E (lihat §3).

Pendaftaran (pengaturan admin, seperti `RegistrationOpen` di Temu):

- **Tertutup**: bawaan saat migrasi. Hanya lewat undangan.
- **Undangan**: admin membuat kode undangan (sekali pakai / N kali, kedaluwarsa).
- **Terbuka**: siapa pun bisa daftar. Wajib bersama batas di §5.

Hal yang juga harus ada untuk publik:

- Ganti password, keluar dari semua perangkat, **hapus akun** (semua perangkat, langganan push, dan riwayat di
  memori langsung hilang).
- Lupa password: tanpa layanan email, reset hanya bisa dari perangkat yang masih masuk ("Ganti password" tidak meminta
  password lama kalau dikonfirmasi dari perangkat yang sudah tertaut). Kalau semua perangkat hilang → kode pemulihan
  (§3). Pengiriman email (SMTP) = keputusan terpisah, lihat "Belum diputuskan".
- Hash password: tetap PBKDF2-SHA256 600.000 iterasi (standard library). Batas bersamaan 2 hitungan sudah ada.
  Pertimbangkan menaikkannya, karena pendaftaran terbuka = lebih banyak hitungan.

## 2. Penyimpanan

Sekarang: `settings.json` + `devices.json`, dibaca sekali saat start, ditulis atomik. Cukup untuk ratusan sampai
sekitar seribu akun. Rencana:

- Tahap awal: `users.json` + `devices.json` (dengan `userId`), pola tulis atomik yang sama. Tetap standard library saja.
- Kalau melewati sekitar seribu akun / tulis sering: pindah ke SQLite. Ini butuh dependensi
  (`modernc.org/sqlite`, pure Go) → **melanggar aturan "standard library saja"**, jadi keputusan pemilik.
- Isi clipboard **tetap hanya di memori** (aturan tidak berubah). Yang tersimpan di disk hanya akun, hash, kunci
  publik perangkat, dan kunci akun yang terbungkus (ciphertext).

## 3. Enkripsi ujung ke ujung

### Pilihan algoritma: semua bawaan platform, tanpa kripto buatan sendiri

| | Mac | Android | PWA |
|---|---|---|---|
| Isi (AEAD) | CryptoKit `AES.GCM` | `javax.crypto` AES/GCM | WebCrypto `AES-GCM` |
| Pertukaran kunci | CryptoKit `P256.KeyAgreement` | `KeyAgreement` ECDH P-256 | WebCrypto `ECDH` P-256 |
| Turunan kunci | `HKDF<SHA256>` | HKDF (kode kecil di atas `Mac` HmacSHA256) | WebCrypto `HKDF` |

Kenapa bukan ChaCha20 / X25519 seperti mode Wi-Fi lokal dan Temu: WebCrypto tidak punya ChaCha20, dan X25519 belum
merata di semua browser HP. AES-256-GCM + P-256 ada di ketiga platform, jadi tidak perlu `AEAD` JS buatan sendiri
seperti di `enum Page`. **Mode Wi-Fi lokal tidak berubah.**

### Kunci

- **Kunci akun (AK)**: 32 byte acak, dibuat di perangkat **pertama** saat daftar. Server tidak pernah melihatnya.
- **Kunci perangkat**: pasangan P-256 per perangkat. Kunci privat di Keychain (Mac,
  `…ThisDeviceOnly`), Android Keystore, atau IndexedDB sebagai `CryptoKey` **non-extractable** (PWA, supaya XSS
  pun tidak bisa mengekspor kuncinya). Kunci publik diunggah ke server (`PUT /api/keys`, sekali per perangkat, seperti
  Temu).
- AK disimpan di setiap perangkat. Di server hanya ada salinan **terbungkus**: AK dienkripsi untuk kunci publik tiap
  perangkat (untuk sinkron rotasi), dan AK dienkripsi dengan kode pemulihan.
- **Kode pemulihan**: 128-bit acak, ditampilkan sekali saat daftar (dalam bentuk kata / base32). Server menyimpan
  `AES-GCM(AK, HKDF(kode))`. Karena kodenya acak 128-bit (bukan password), membobol server tidak membuka AK.
  Hilang kode + hilang semua perangkat = riwayat tidak bisa dibuka. Tidak masalah, karena riwayat memang sementara;
  cukup buat AK baru.

### Menambah perangkat

1. **QR / link dari perangkat sendiri (utama)**: perangkat yang sudah masuk → "Tambah perangkat". Isinya
   `https://server/#pair=<kode>&k=<AK>`. Bagian `#…` **tidak pernah dikirim ke server** oleh browser. Kode
   menukarkan token perangkat (seperti sekarang), `k` langsung jadi AK. Risikonya sama dengan QR sekarang
   (foto layar dalam 5 menit), dan sudah diterima di `keamanan.md`.
2. **Login password di perangkat baru**: token didapat, tapi belum punya AK. Perangkat baru menampilkan
   "Setujui dari perangkat lain" + 6 digit sidik kunci publiknya. Perangkat lama menerima permintaan, pengguna
   mencocokkan digitnya, lalu perangkat lama membungkus AK untuk kunci publik perangkat baru. Alternatif: ketik
   kode pemulihan.
3. Link setup dari **admin dihapus** untuk pengguna. Admin = operator, bukan pemilik data.

### Format item (versi di depan supaya bisa naik)

```
POST /api/text|image   body: { v:1, kid, nonce, ct }      // ct = AES-GCM(AK_kid, isi, aad)
aad = "PL2|item|" + userId + "|" + kind + "|" + clientSession
isi = teks UTF-8, atau { mime, bytes } untuk gambar
```

- `kid` = id generasi AK (naik saat rotasi). Perangkat menyimpan beberapa AK terakhir.
- Server hanya membatasi **ukuran ciphertext** (batas lama dihitung dari ciphertext).
- Pengecekan jenis gambar pindah ke **perangkat penerima** setelah dekripsi: magic bytes PNG/JPEG/GIF/WebP/HEIC,
  **tanpa SVG** (aturan lama tetap). Tampilkan lewat `blob:` URL di `<img>`. Teks tetap lewat `textContent`.
  CSP tetap tanpa `unsafe-*` (perlu `img-src blob:`).
- Teks polos ditolak server setelah masa peralihan (lihat §6), supaya tidak ada perangkat yang diam-diam mengirim
  tanpa enkripsi. Ini meniru `e2eFriends` di Temu.

### Mencabut perangkat = rotasi AK

Cabut perangkat → perangkat lain (yang sedang daring) membuat AK baru, membungkusnya untuk semua kunci publik yang
tersisa + kode pemulihan, lalu riwayat lama di server dihapus (memang sementara). Perangkat yang dicabut masih
memegang AK lama, tapi tokennya sudah mati dan item baru memakai AK baru. Selama belum ada perangkat daring yang
merotasi, server menahan kiriman baru (status "menunggu perangkat lain untuk memperbarui kunci").

### Notifikasi (Web Push)

Sekarang payload berisi `preview` teks (`push.go`, `notifyDevices`). Dengan E2E, payload berisi `{id, kind, from,
ct}`. Service worker membuka `ct` dengan AK dari IndexedDB lalu menampilkan pratinjau. Kalau `ct` terlalu besar untuk
batas payload push (sekitar 3 KB), kirim tanpa pratinjau ("Kiriman baru dari Mac"). Payload push sudah dienkripsi
`aes128gcm` ke browser, jadi layanan push (Google / Apple / Mozilla) tetap tidak melihat isinya.

### Yang tetap terlihat server (metadata)

Email akun, daftar & nama perangkat, kapan dan seberapa sering mengirim, ukuran, teks atau gambar, pakai notifikasi
atau tidak, alamat IP. Tulis ini di halaman privasi. Nama perangkat bisa ikut dienkripsi nanti (tahap lanjut).

## 4. Perubahan per bagian

**Server (`server/`)**

- `auth.go`: pengguna, daftar / masuk / keluar / hapus akun, undangan, perangkat milik pengguna, pairing per pengguna,
  persetujuan perangkat baru (relay permintaan + kunci publik).
- `store.go`: `store` per pengguna, batas per pengguna + batas global memori, buang store yang menganggur.
- `http.go`: semua handler `/api/` mengambil `userId` dari token. Endpoint baru: `/api/register`, `/api/keys`,
  `/api/keys/wrapped`, `/api/devices/approve`, `/api/account` (DELETE).
- `admin.go`: jumlah pengguna (tanpa isi), nonaktifkan / hapus pengguna, mode pendaftaran, undangan, batas. Tidak ada
  endpoint yang menampilkan isi, kunci terbungkus, atau membuat token pengguna.
- `push.go`: target per pengguna, payload terenkripsi.
- Tes: isolasi antarpengguna (wajib), server menolak item tanpa `v`/`ct` setelah peralihan, rotasi AK, batas.

**PWA (`server/web/`)**: halaman daftar / masuk, tampilan kode pemulihan, "Tambah perangkat" (QR), "Setujui
perangkat", modul kripto kecil di atas WebCrypto (berkas JS terpisah, tanpa CDN), dekripsi di `app.js` dan `sw.js`.

**Mac (`Sources/PasteLAN/main.swift`)**: login akun (ganti "Atur server & login…"), kunci perangkat + AK di Keychain,
enkripsi sebelum kirim, dekripsi saat terima, "Tambah HP" berisi `k=`, sheet persetujuan perangkat. `PasteServer`
tetap hanya Foundation; CryptoKit hanya di bagian Mac. Uji enkripsi ⇄ dekripsi bisa dibuat dengan swift-crypto di
Linux, atau cukup diuji di workflow macOS.

**Android (`android/`)**: sama dengan Mac. Kunci di Android Keystore, AK dibungkus kunci Keystore.
`scripts/test-android.sh` diperluas: dua akun, saling tidak terlihat.

## 5. Siap publik: batas & penyalahgunaan

Karena server buta isi, server tidak bisa memoderasi. Pertahanannya: kuota kecil dan umur pendek.

- Per pengguna: jumlah item, total byte, ukuran gambar maksimum, kiriman per menit, jumlah perangkat (mis. 10).
- Global: batas memori total (tolak kiriman saat penuh, jangan crash), jumlah akun maksimum, akun menganggur
  sekian hari → riwayatnya dibuang dari memori (akun tetap ada).
- Pendaftaran terbuka: batas per IP (/64 untuk IPv6) per jam. Tanpa CAPTCHA pihak ketiga (melanggar aturan
  tanpa CDN). Kalau perlu, pakai tantangan proof-of-work kecil di JS sendiri.
- Login: batas percobaan per IP **dan per akun** (sekarang hanya per IP + global).
- Halaman `/privasi` dan `/ketentuan`: apa yang disimpan, apa yang terlihat server, batas E2E di browser (lihat "Apakah layak?"), cara
  hapus akun. Untuk pengguna di Indonesia, UU PDP (UU 27/2022) relevan: pemberitahuan privasi, hak hapus, dan
  pemberitahuan kebocoran. Ini bukan nasihat hukum; cek sebelum rilis.
- Log server tidak boleh memuat email / IP lebih lama dari perlu. Isi memang tidak pernah di-log.

## 6. Tahapan & peralihan (pemilik sekarang jadi pengguna #1)

Ini **breaking change** (format API & login) → versi **`2.0.0`**.

1. **Akun + isolasi, tanpa E2E dulu** (bisa dirilis tertutup / undangan): migrasi otomatis, perangkat yang ada di
   `devices.json` jadi milik pengguna #1. Password perangkat lama = password akun #1 (minta ganti email/username saat
   masuk admin pertama). Link setup admin → dipindah jadi "Tambah perangkat" di sisi pengguna.
2. **Klien bisa membaca E2E** (Mac, Android, PWA): membuat kunci, mengunggah kunci publik, mendekripsi `v:1`. Masih
   mengirim teks polos kalau ada perangkat yang belum punya kunci.
3. **Kirim E2E**: begitu semua perangkat akun punya kunci, klien hanya mengirim terenkripsi. Ke akun yang perangkatnya
   belum semua siap: kirim polos + keterangan "belum terenkripsi — perbarui aplikasi di …".
4. **Wajib E2E**: server menolak item polos. Baru setelah ini pendaftaran boleh **terbuka**.
5. Lanjutan: nomor keamanan perangkat, nama perangkat terenkripsi, pemberitahuan "perangkat baru ditambahkan" di semua
   perangkat.

Tracker kerja dibuat di `_todo/multi-user/00-tracker.md` saat mulai dikerjakan.

## Belum diputuskan (tanya pemilik)

- Identitas akun: **email** (perlu verifikasi kalau ingin reset lewat email) atau **username** saja (lebih privat,
  tanpa SMTP, seperti AI Todo).
- Pengiriman email (verifikasi / reset) atau tidak sama sekali.
- Tetap JSON (standard library) atau SQLite (dependensi) untuk akun.
- Mode pendaftaran saat rilis publik: undangan dulu, atau langsung terbuka.
- Apakah PWA tetap boleh dipakai untuk akun E2E (dengan peringatan), atau E2E penuh hanya untuk aplikasi native.
- Satu server publik milik pemilik, atau tetap "pasang server sendiri" + server publik sebagai pilihan.
- Kuota angka pasti (item, MB, perangkat, akun).
