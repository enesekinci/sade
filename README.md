# Sade

macOS için küçük, sade bir video oynatıcı. Videoyu Apple'ın kendi altyapısıyla (AVFoundation) ve donanımsal çözmeyle oynatır; amacı az pil ve az bellek harcamak.

*A small, low-energy video player for macOS built on AVFoundation. The interface is in Turkish.*

## Özellikler

- **Biçimler:** mp4, m4v ve mov doğrudan açılır. mkv, avi, webm, ts, flv, wmv ve benzerleri ffmpeg ile geçici bir mp4'e çevrilir. Görüntü H.264 ya da HEVC ise yeniden kodlanmaz, kalite kaybı olmaz.
- **Tek pencere ya da ayrı pencereler:** Dosya → *Dosyaları ayrı pencerelerde aç* seçiliyken her video kendi penceresinde açılır. Kapalıyken hepsi tek pencerede listelenir. *Yeni pencerede aç…* (⌥⌘O) her iki durumda da çalışır.
- **Altyazı:** srt, vtt ve gömülü metin altyazılar; boyut ve gecikme ayarı. Aynı adlı altyazı kendiliğinden yüklenir, Türkçe altyazı öncelikli seçilir. Windows-1254 kodlu dosyalar da okunur.
- **Oynatma:** ses parçası seçimi, bölümler, hız, A-B tekrarı, kare kare ilerleme, kaldığı yerden devam.
- **Görüntü:** resim içinde resim, döndürme, aynalama, ekran görüntüsü, her zaman üstte.
- **Enerji:** pencere görünmüyorken görüntü çözülmez, yalnızca ses çalar. Video oynarken ekran kararmaz, duraklatınca Mac normal uyur.

## Kurulum

Hazır paket yok, kaynaktan derlenir. Xcode Komut Satırı Araçları gerekir:

```bash
xcode-select --install
```

mkv, avi gibi biçimler için (isteğe bağlı):

```bash
brew install ffmpeg
```

Derleyip `~/Applications` altına kurmak için:

```bash
./build.sh
```

Yalnızca macOS 27 ve Apple Silicon üzerinde denendi. Kod macOS 13 ve sonrasını hedefler.

## Kısayollar

| Tuş | İş |
|---|---|
| Boşluk | Oynat / duraklat |
| ← / → | 5 sn geri / ileri (⇧ ile 30 sn) |
| ↑ / ↓ | Ses düzeyi |
| F, çift tıklama | Tam ekran |
| M | Sesi kapat |
| N / P | Sonraki / önceki video |
| L | Oynatma listesi (görüntünün sağ üstündeki düğme de açar) |
| X / C / Z | Yavaşlat / hızlandır / normal hız |
| , / . | Önceki / sonraki kare |
| A | Ses parçasını değiştir |
| G / H | Altyazıyı erken / geç göster |
| R | A-B tekrarı |
| S | Ekran görüntüsü (Resimler/Sade) |
| ⌘O / ⌥⌘O | Aç / yeni pencerede aç |
| ⌘J | Zamana git |
| ⌘T | Altyazı yükle |
| ⌥⌘T | Her zaman üstte |

## Testler

`./build.sh --test`, kurulu uygulamaya karışmayan `build/SadeTest.app` kopyasını üretir. Testler uygulamanın içinden çalışır:

```bash
build/SadeTest.app/Contents/MacOS/Sade --selftest video.mp4
```

Diğerleri: `--windows bir.mp4 iki.mp4`, `--formats dosya…`, `--extras video.mkv video.mp4`, `--loose video.mp4` (beklenen dosyalar `Tests.swift` içinde yazıyor).

## Lisans

[MIT](LICENSE)
