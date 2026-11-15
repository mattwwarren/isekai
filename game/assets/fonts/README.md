# Fonts

The game's two typefaces (RFC 0018 S2, #1075; D-TYPEFACE). Both are static
(non-variable) `.ttf` files under the SIL Open Font License 1.1, committed with
their licence text beside them. Both import with
`multichannel_signed_distance_field=true` (MSDF), so text stays sharp under a
scaled panel or a zoomed camera.

The project wires the sans through `gui/theme/custom_font` (which also sets
`ThemeDB.fallback_font`, so `draw_string` text uses it) and through
`res://ui/isekai_theme.tres`. The serif is used only by the theme's `CardLabel`
variation, and by `IntroSequence`'s card label, which applies letter spacing
through a `FontVariation` over that variation's font.

## Inter Regular

- File: `Inter-Regular.ttf` (411640 bytes)
- Licence: `Inter-OFL.txt` (the release's `LICENSE.txt`, verbatim)
- Release: Inter v4.1, https://github.com/rsms/inter/releases/download/v4.1/Inter-4.1.zip
- Path in the release: `extras/ttf/Inter-Regular.ttf`
- SHA-256: `40d692fce188e4471e2b3cba937be967878f631ad3ebbbdcd587687c7ebe0c82`

## Source Serif 4 Regular

- File: `SourceSerif4-Regular.ttf` (261868 bytes)
- Licence: `SourceSerif4-OFL.txt` (the release's `LICENSE.md`, verbatim)
- Release: Source Serif 4.005R,
  https://github.com/adobe-fonts/source-serif/releases/download/4.005R/source-serif-4.005_Desktop.zip
- Path in the release: `TTF/SourceSerif4-Regular.ttf` (the plain Regular cut,
  not an optical-size cut)
- SHA-256: `e5a4ee6a3d87bb9024796be390c6771e2a0eb1883dae25effaf57ca01668e24b`

To verify: `sha256sum game/assets/fonts/*.ttf`.
