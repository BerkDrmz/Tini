# Tını

Tını, Spotify ve Apple Music ile çalışan bir macOS menü çubuğu uygulaması. Dönen plak, albüm kapağı, ritim ışıkları ve zamanlı sözleri masaüstünde veya desteklenen Mac’lerin kilit ekranında gösterir. Oynatmayı bağlı müzik uygulaması yönetir.

[**Apple Silicon için indir**](https://github.com/BerkDrmz/Tini/releases/latest) · [Kurulum](#kaynaktan-kurulum) · [Vokal senkronu](#vokale-göre-fark-nasıl-ölçülüyor)

![Turuncu ışıklarla aydınlatılan pikap, günbatımı kapağı ve oynatma kontrolleri](screenshots/pikap.jpg)

## Tını’dan görüntüler

| Satır görünümü | Yıldızlar |
| --- | --- |
| [![Kapak yanında vurgulanan şarkı sözleri](screenshots/satirlar.jpg)](screenshots/satirlar.jpg) | [![Günbatımı üzerinde kelimeleri birleştiren takımyıldız](screenshots/yildizlar.jpg)](screenshots/yildizlar.jpg) |
| Etkin satır öne çıkar. | Söylenen kelimeler ekranda birbirine bağlanır. |

<details>
<summary>Ritim Işığı ayarlarını göster</summary>

<br>

<img src="screenshots/ritim-isigi.jpg" width="680" alt="Ritim Işığı ayarlarında çizgi, kenar, köşe ve yan ışık seçenekleri">

</details>

Görüntüler 0.4.43 geliştirme sürümündeki görünümlerden, örnek kapak ve sözlerle alındı. Kilit ekranı sahneleri uygulamanın test penceresinde gösterildi.

## Kaynaktan kurulum

macOS 14 veya üzeri, Swift ve güncel bir Xcode kurulumu gerekir. Uygulamaya özel ses yakalama macOS 14.2 ve üzerinde kullanılabilir. İlk derlemede SwiftPM bağımlılıkları indirir.

```sh
git clone https://github.com/BerkDrmz/Tini.git
cd Tini
TINI_STRICT_SIGNATURE=1 bash scripts/build-app.sh --component-update
bash scripts/install-app.sh
open "$HOME/Applications/Tini.app"
```

Kurulumdan önce çalışan Tını’yı kapat. Kurucu önceki uygulamanın yedeğini tutar. Paket yerel olarak imzalanır. Apple noter onayı yoktur. Yukarıdaki sıkı imza seçeneğiyle yeni derlemelerde izinler tekrar sorulabilir. Aynı seçeneği kullanmadan derlediğinde yerel imza gereksinimi uygulama kimliğine bağlanır.

## İlk kullanım

1. Spotify veya Apple Music’te müzik aç. Tını’ya kullandığın oynatıcı için Otomasyon izni ver.
2. **Şarkı Sözleri** bölümünde **Yıldızlar** stilini seç. Sözler için çevrimiçi kaynaklar veya kendi dosyan kullanılabilir. Çevrimiçi aramada parça bilgileri sağlayıcıya iletilir.
3. İstersen **Sesle otomatik senkron** seçeneğini aç. İlk kullanımda yerel model indirilir ve macOS ses yakalama izni isteyebilir. Model ve paketler **Güncellemeler** bölümünden denetlenebilir.
4. **Eşleşme ayrıntıları** bölümünde başlangıç sayısı, medyan erken veya geç kalma, ortalama mutlak fark ve mutlak farkların 95. yüzdelik değeri görünür.

Kilit ekranı görünümünün kullanılabilirliği macOS sürümüne ve sistem izinlerine bağlıdır. Tını sistemin kilit açma işlemini yönetmez. Kilit ekranında gösterilen bilgiler diğer kişiler tarafından görülebilir.

## Vokale göre fark nasıl ölçülüyor?

Yıldızlar görünürken ilk görünür çizim komutunun zamanı, yerel ses modelinin aynı ifade için verdiği başlangıçla karşılaştırılır. Çıkış gecikmesi hesaba katılır. Çözümlemenin bittiği an ve sonradan öğrenilen senkron düzeltmesi geçmiş ölçümü değiştirmez. Yalnızca yeterince güvenilir, tek bir konuma eşleşen ifadeler alınır. Satır zamanlı kaynaklarda sadece satır başlangıçları kullanılır.

Özet son 64 benzersiz başlangıcı kapsar. Eşleşme yoksa sonuç boş kalır. Yeni bir dinleme oturumunda ölçümler sıfırlanır. Bu değerler tahminidir. Ses modeli vokali yanlış zamanlayabilir ve çizimden sonra ekranın kareyi sunması zaman alır. Bu ölçüm ayrı bir ses çözümlemesi başlatmaz. Ses örnekleri ölçüm amacıyla dosyaya yazılmaz. Yerel çalışma durumu dosyası parça bilgileri içerebilir ve herkese açık paylaşılmamalıdır.

### Bağımsız kontrol

[MIREX söz ve ses hizalama değerlendirmesindeki](https://music-ir.org/mirex/wiki/2024%3ALyrics-to-Audio_Alignment) elle işaretlenmiş başlangıç yaklaşımını ekranla birlikte kullanabilirsin.

1. Kullanma hakkın olan bir ses örneğiyle ekranı ve hoparlörü aynı cihazla tek kayıtta çek. Özel bilgileri kadraja alma. Kayıt cihazının kendi ses ve görüntü sapmasını ölçmek için aynı anda görülen ve duyulan bir alkışın temas karesini ve ses başlangıcını işaretle.
2. Her ifade için ilk duyulan vokali ses dalgasında, kelimenin ilk göründüğü kareyi görüntüde işaretle. İkisini de kaydın başından itibaren milisaniye cinsinden yaz. 60 kare/sn kayıtta bir kare yaklaşık 16,7 ms sürer. Belirsiz girişleri ayır ve birden fazla bölümden örnek al.
3. Yalnızca sayıları aşağıdaki biçimde `olcum.csv` dosyasına kaydet. Örnek sayılar sentetiktir.

```csv
vocal_ms,display_ms
1000,960
2400,2510
```

```sh
python3 scripts/measure-sync.py olcum.csv --baseline-ms 10
```

`--baseline-ms` kayıt cihazındaki görüntü zamanı eksi ses zamanıdır. Bilinmiyorsa atlanabilir ve kayıt sapması sonuca dahil olur. Araç her çift için görüntüden vokal zamanını ve bu sapmayı çıkarır. Negatif sonuç sözlerin erken, pozitif sonuç geç göründüğünü belirtir. Video, müzik veya söz dosyası gerekmez. Araç yalnızca yerel CSV dosyasını okur.

## Geliştirme

```sh
swift test -c release
python3 scripts/test_measure_sync.py
```

SwiftPM hedefleri `YankiCore` ve `Yanki` adlarını korur. Bağımlılıklar ve sürümleri [Package.resolved](Package.resolved) dosyasındadır. [Üçüncü taraf bildirimleri](Resources/ThirdPartyNotices.txt) uygulama paketine de eklenir.
