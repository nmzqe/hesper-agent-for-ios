# WenxiaFormula implementation

Updated 2026-09-09. The development App now links this local package. It contains an independent tokenizer, AST, parser, Core Text typesetter and Core Graphics painter. No SwiftMath source, binary or font file is copied or bundled.

## Public API

~~~swift
let document = try FormulaCompiler.compile(source: latex, mode: .inline)
let layout = try FormulaTypesetter.layout(
    document: document,
    style: FormulaStyle(fontSize: 20, availableWidth: width, mode: .inline)
)
let image = try FormulaPainter.render(
    layout: layout,
    color: FormulaColor(red: 0, green: 0, blue: 0),
    scale: scale
)
~~~

Compiler preserves source and UTF-16 token ranges. Structural nodes carry ranges, but some cover only the initiating command; a complete source map is not yet implemented. Unknown commands, malformed arguments, mismatched groups/environments and budgets throw diagnostics. Typesetter checks manually constructed ASTs too.

## Implemented behavior

- Rows, numbers, Greek and Unicode symbols, common relations/operators, math spacing, nested scripts and primes.
- frac/dfrac/tfrac/cfrac, binom/dbinom/tbinom/choose/atop, radicals and degrees, left/right and manually sized delimiters.
- Large operators with display limits or side scripts; explicit limits/nolimits. Named functions and operatorname; limsup/liminf/Pr retain operator semantics.
- Accents, stretched arrows, over/under annotations and braces, border-only boxes, phantom/hphantom/vphantom and directional cancellation. Common not relations use Unicode; other operands retain their node plus a cancellation stroke.
- Matrix variants, cases, aligned/align/eqalign/split/gather/equation, substack, array/subarray/alignedat. Cells retain script structure and explicit empty trailing columns; columns have local alignment.
- Text preserves CJK, Unicode and escaped symbols. Math font scopes use system fonts, traits and Unicode mathematical alphabets. boldsymbol and mathbf are distinct. No external math font is embedded.
- Textcolor parses a math body; explicit text remains a text node. Colors support #RRGGBB and nine names. Invalid colors throw instead of becoming black.
- The painter creates sRGB premultiplied RGBA images with untouched pixels transparent. Theme colors reach Core Text glyphs and strokes. boxed/fbox only draw borders; colorbox/fcolorbox fills are disabled by product policy and emit a warning.
- CTLine shaping happens during measurement once; painting reuses the immutable line. Fonts are reused within each measurement context. Actual ink extents determine safety margins and stretchy delimiter height.
- Parser/layout budgets cover source/tree depth/node and grid sizes. Painter checks actual scaled dimensions and area before allocating a bitmap.

## App integration

MathView caches documents, layouts and rasters. Layout keys include source/mode/size, raster keys additionally include resolved RGBA and scale. Display rendering uses a worker actor and returns an immutable CGImage; inline cold rendering still runs on the main actor. The App displays original source on errors or limits, with no second formula renderer or string-rewrite retry.

RichMarkdownRenderer preserves the original formula. MessageBubble uses the same formula package for inline and display content. SwiftMath is absent from the active project and all three Package.resolved files. Historic backups intentionally retain old dependency information.

## Verification and remaining work

42 tests passed on macOS and an iOS 26.5 simulator. The 76-item corpus is compiled/laid out in inline and display mode and rendered with black and white foregrounds (304 rasters), checking visible ink and transparent edges. Eight malformed corpus items are rejected in both modes. The App builds for Simulator Debug with Xcode 26.6 and iPhoneOS Release with Xcode 27 beta, signing disabled.

[RESULTS.md](Verification/RESULTS.md) records commands, logs, source hashes, backup and preview paths. PNGs were generated, but the image tools did not display them to either reviewer, so there is no completed visual sign-off. The earlier report claiming selected images had been visually confirmed is superseded.

This is development source integration, not full SwiftMath parity certification. The corpus is not exhaustive. System font metrics/stretching are not full OpenType MATH support; precise TeX spacing, script styles, italic correction, delimiter assembly and visual font parity need broader validation. There is no arbitrary macro expansion, package loading or TeX line breaking. Array supports l/c/r only; subarray a single l/c; alignedat 1–64 pairs. Complex colors/array rules are rejected. Some source ranges are incomplete. Explicit background filling is intentionally disabled.

No real model API or real credentials were used. At the user's subsequent request, a signed Release build was installed and launched on their <设备名> (iPhone 14 Pro Max); see Verification/device-installation.json. Real-device theme/streaming/retry/image/scroll behavior and formula-dense performance remain open, as do the separate chat black-screen, scroll-jump and reasoning-height tasks.
