# Image Tiles

Splits one piece of art across up to 24 printable sheets, for Android phones and
tablets, iPhone and iPad.

1. Open an image from Photos or Files, or share it from another app.
2. Stretch it with two fingers. New sheets appear by themselves and the view
   zooms out to show them all. The slider does the same.
3. Print, share or save. You get one PDF with one page per sheet.

## Quality

The PDF contains the original image once, at full resolution, and each page
shows it through its own window. Nothing is cropped, resized or recompressed.

| Format | What happens |
| --- | --- |
| JPEG | The file's own bytes go into the PDF. |
| PNG | Every pixel value is kept, including 16-bit colour and transparency. |
| WebP, HEIC and others the device can read, interlaced PNG | Decoded once at full size in 8-bit sRGB, then stored without loss. |

Colour profiles in PNG and JPEG, such as Display P3 from an iPad, are kept.
PSD and PDF files do not open: export PNG from the art app instead.

Printing bigger spreads the same pixels over more paper. The app shows the
resulting pixels per inch (PPI) so you can see when art needs a larger canvas.

## Printing

Choose **100%** or **Actual size**, not Fit to page. Each sheet has a 5 mm white
border because most printers cannot print to the edge. Trim along the corner
marks and tape the sheets together. The labels read A1, A2, ... left to right
and A, B, ... top to bottom.

## Test builds

Every push to `main` builds both apps under
[Releases](https://github.com/Chiko-dev/Image-Tiles/releases).

**Android:** open `Image-Tiles.apk` on the phone and allow the install.

**iPad:** `Image-Tiles-unsigned.ipa` has no Apple signature, so it cannot be
opened directly. Either install it from a computer with
[Sideloadly](https://sideloadly.io) and a free Apple ID (it stops opening after 7
days and must be installed again), or join the Apple Developer Program and send
it through TestFlight.

## Development

Needs Flutter 3.50.4.

    flutter test
    flutter run
    dart run tool/tile.dart art.png sheets.pdf 9   # same engine, no app

`lib/src/engine` has the layout maths and PDF writer and does not depend on the
interface in `lib/src/ui`. `android/app/sideload.keystore` only signs test builds;
create a private key before publishing to Google Play.
