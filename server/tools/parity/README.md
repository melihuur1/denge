# Dart / TypeScript fizik uyumluluk referansları

`test/physics/dartReference.ts`, mobil Dart prototipinin
(`mobile/lib/game/prototype/ball_simulation.dart`) **duvarsız** fizik
sonuçlarını içerir. `npm test` bu sabit dosyayı kullanır; Dart SDK gerektirmez.

Referansları yalnızca mobil fizik bilinçli olarak değiştiğinde ya da yeni
senaryo eklendiğinde yeniden üretin.

## Dosyalar

| Dosya | Görev |
| --- | --- |
| `scenarios.json` | Ortak girdi dizileri (Dart ve TS aynı senaryoları çalıştırır) |
| `dart_parity.dart` | Mobil Dart fiziğini göreli yolla, salt okunur içe aktarır ve sonuçları `out/dart_results.json` dosyasına yazar |
| `gen_reference.mjs` | Senaryoları ve Dart sonuçlarını `test/physics/dartReference.ts` dosyasına dönüştürür |

`out/` klasörü üretilen ara çıktıdır (`.gitignore` içinde).

## Yeniden üretme (server dizininden)

Dart SDK gerekir; Flutter SDK ile gelen `dart` yeterlidir
(ör. `<flutter>/bin/cache/dart-sdk/bin/dart`).

```sh
dart run tools/parity/dart_parity.dart
node tools/parity/gen_reference.mjs
npm test
```

Mobil projede hiçbir dosya değişmez; betik yalnızca fizik kaynak dosyasını okur.
Senaryolar varsayılan fizik parametrelerini kullanır. İç duvarlar yalnızca
TypeScript tarafında vardır ve bu karşılaştırmanın kapsamı dışındadır.
