{{flutter_js}}
{{flutter_build_config}}

// Nothing is loaded from another site. CanvasKit comes from ./canvaskit/
// (built with --no-web-resources-cdn), the fonts are bundled (Roboto, Material
// Icons), and fallback fonts for a missing character are looked for on this
// site only, instead of Google Fonts. No service worker (--pwa-strategy=none).
_flutter.loader.load({
  config: {
    fontFallbackBaseUrl: "assets/fonts/fallback/",
  },
});
