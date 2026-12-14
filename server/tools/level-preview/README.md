# Bölüm önizlemeleri (SVG)

`levels/*.json` bölümlerinden SVG önizleme üretir. Yalnızca Node.js yerleşik
modüllerini kullanır; ek bağımlılık gerekmez.

## Üretme (server dizininden)

```sh
npm run build
node tools/level-preview/render.mjs            # geometri + kayıtlı çözüm yörüngesi
node tools/level-preview/render.mjs --no-path  # yalnızca geometri
```

Çıktılar: `tools/level-preview/out/level-01.svg`, `level-02.svg`, `level-03.svg`
(`out/` üretilen dosyalardır, `.gitignore` içindedir). SVG dosyaları tarayıcıda açılabilir.

## Nasıl çizilir

- Bölümler, oyunun kullandığı derlenmiş yükleyiciyle (`dist/src/levels`) okunur
  ve doğrulanır; elle çizilmiş temsili geometri yoktur.
- Yörünge, `test/levels/solutions/<id>.solution.json` girdilerinin gerçek fizik
  çekirdeğinde (GameRound) adım adım yeniden oynatılmasıyla hesaplanır.
- Gösterilenler: alan sınırı, 40 birimlik ızgara, duvarlar, delikler (indisli),
  hedef ve kazanma bölgesi (hedef yarıçapı − 16), başlangıç topu, isteğe bağlı
  yörünge ve son konum.
