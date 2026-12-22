# Image Tiles

Splits one piece of art across up to 24 printable sheets.

**iPad, iPhone or any computer:** open <https://chiko-dev.github.io/Image-Tiles/>.
In Safari, use Share, then Add to Home Screen, to keep it like an app. Your art
stays on your device; the page never uploads it.

**Android:** install `Image-Tiles.apk` from
[Releases](https://github.com/Chiko-dev/Image-Tiles/releases).

1. Open an image from Photos or Files. The installed apps also accept images
   shared from other apps.
2. Stretch it with two fingers. New sheets appear by themselves and the view
   zooms out to show them all. The slider does the same. On a computer, use the
   mouse wheel, or drag an orange side of the art for a precise size.
3. Press Export, enter the client's name and the tattoo date, then save, print or
   share. You get one PDF with one page per sheet.

The Stencil button turns any picture into a stencil. **Texture** keeps hair, fur
and the deepest shadows. **Lines** draws only outlines, with dashed lines around
the shadows, closer together where it is darker. Press the button again to get the
untouched original back.

**Remove background** keeps only the subject of a photo, on white. It works on
its own or together with Stencil. The first time, the website downloads about
60 MB for it and keeps the largest part. The photo itself never leaves the
device. It needs a clear subject, and fine hair at the edge can get lost. The
installed apps do not have it yet.

**Matching marks** makes neighbouring sheets print the same strip of art, 10 mm
wide, with numbered crosses on it. Cut along the dashed lines, start with A1, and
lay each next sheet over the edge of the one before, 1 on 1 and 2 on 2. A small
slip then leaves no white gap. The marks go where the art is lightest. Every sheet
holds slightly less art this way.

The Sharpen slider is off at the start, and then the PDF holds the original
pixels. Turned up, it redraws large prints at up to 300 pixels per inch with firm
edges. Lines keep their width and soft shading stays as it is, but it cannot add
detail that was never drawn.

Export makes one PDF, or a PNG image for each sheet. The PNGs hold the art's own
pixels, cut exactly between two of them, and note their printed size.

Drag a corner of the art to turn it, or tap a corner for a quarter turn. In a PDF
and in quarter-turned PNGs the original pixels stay as they are. PNGs at other
angles have to be redrawn. Dashed lines mark one rectangle around the drawing,
across all sheets, so the pieces line up after cutting.

The drawing decides how many sheets are needed. Blank paper around it, inside the
image, may hang off the sheets, so the drawing can use all of their room.

Every saved export gets its own folder, such as `Anna - 2026-12-24`, inside the
export folder you pick with the button next to Export. The folder button beside
the slider lists them. Safari cannot write to a folder, so on an iPad the website
keeps exports in the browser; use Print or share, then Save to Files, to keep a
copy outside it.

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
border because most printers cannot print to the edge. Cut along the dashed
lines and tape the sheets together. The labels read A1, A2, ... left to right
and A, B, ... top to bottom.

## Builds

Every push to `main` tests and publishes the website, and builds the Android and
iOS apps under [Releases](https://github.com/Chiko-dev/Image-Tiles/releases).
`Image-Tiles-unsigned.ipa` has no Apple signature, so it only installs through a
sideloading tool. A signed app needs the Apple Developer Program.

## Development

Needs Flutter 3.50.4.

    flutter test
    flutter run
    flutter run -d chrome
    dart run tool/tile.dart art.png sheets.pdf 9   # same engine, no app

`lib/src/engine` has the layout maths and PDF writer and does not depend on the
interface in `lib/src/ui`. `lib/src/platform` holds what differs between the apps
and the website. `e2e/web_test.mjs` and `e2e/update_test.mjs` test the website in a real browser, after `tool/stamp_web.sh`. `android/app/sideload.keystore` only signs test builds;
create a private key before publishing to Google Play.
