import SwiftUI

/// The look of the Settings app in iOS 6 for YouTube's own pages, in the colors of the theme. It only changes colors, edges
/// and the header, which the app has its own bar for. What YouTube renames one day looks as YouTube has it.
enum YouTubeLook {
    @MainActor static var style: String {
        let look = Classic.look
        func color(_ hex: Int) -> String { "#" + String(format: "%06x", hex) }
        func gradient(_ colors: [Int]) -> String {
            "linear-gradient(rgba(255,255,255,.3), rgba(255,255,255,.08) 50%, transparent 50%), linear-gradient(\(colors.map(color).joined(separator: ", ")))"
        }
        let pages = """
            ytm-pivot-bar-renderer, ytm-mobile-topbar-renderer, #header-bar, .mobile-topbar-header, .mobile-topbar-header-background,
            yt-top-bar-view-model, ytm-search-bar-entry-point-view-model { display: none !important }
            html { --ytm-topbar-height: 0px; --header-bar-height: 0px }
            #app, ytm-app { padding-top: 0 !important }
            #player-container-id, .player-container { top: 0 !important }
            """
        guard !look.isFlat else { return pages }
        let text = color(look.text), edge = color(look.line), cell = color(look.cell)
        return pages + """
            html, body, #app, ytm-app, ytm-browse, ytm-search, ytm-watch, .page-container {
                font-family: "Helvetica Neue", Helvetica, sans-serif !important;
                --yt-spec-base-background: transparent; --yt-spec-general-background-a: transparent;
                --yt-spec-general-background-b: transparent; --yt-spec-general-background-c: transparent;
                --yt-spec-text-primary: \(text); --yt-spec-text-secondary: \(color(look.secondary));
                --yt-spec-10-percent-layer: \(edge);
            }
            html, body { background: repeating-linear-gradient(90deg, \(color(look.stripes)) 0 2px, \(color(look.background)) 2px 7px) !important }
            #app, ytm-app, ytm-browse, ytm-search, ytm-watch, .page-container, ytm-section-list-renderer, ytm-rich-grid-renderer,
            ytm-single-column-watch-next-results-renderer { background: none !important }
            ytm-video-with-context-renderer, ytm-compact-video-renderer, ytm-compact-channel-renderer, ytm-compact-playlist-renderer,
            ytm-slim-video-metadata-section-renderer, ytm-comment-thread-renderer, ytm-slim-owner-renderer,
            ytm-comments-entry-point-header-renderer, yt-lockup-view-model, ytm-feed-nudge-renderer, yt-video-metadata-carousel-view-model {
                display: block; margin: 10px !important; padding: 0 0 8px !important; overflow: hidden;
                background: \(cell) !important; color: \(text) !important;
                border: 1px solid \(edge) !important; border-radius: 10px !important;
                box-shadow: 0 1px 0 rgba(255, 255, 255, \(look.scheme == .dark && look.text == 0 ? ".9" : ".15"));
            }
            h1, h2, h3, h4, .media-item-headline, .slim-video-information-title { font-weight: bold !important; color: \(text) !important }
            a { color: \(color(look.detail)) }
            .ytSpecButtonShapeNextHost:not(.ytSpecButtonShapeNextIconButton), c3-material-button button {
                background: \(gradient(look.main)) !important; color: #fff !important; fill: #fff !important;
                border: 1px solid rgba(0, 0, 0, .45) !important; border-radius: 6px !important;
                text-shadow: 0 -1px 0 rgba(0, 0, 0, .45); box-shadow: 0 1px 0 rgba(255, 255, 255, .5);
            }
            ytm-chip-cloud-chip-renderer .chip-container, ytm-chip-cloud-chip-renderer, chip-shape button {
                background: \(gradient(look.unselected)) !important; color: \(color(look.unselectedText)) !important;
                border: 1px solid #8c8c8c !important; border-radius: 6px !important; font-weight: bold !important;
            }
            ytm-chip-cloud-chip-renderer[selected="true"] .chip-container, chip-shape button[aria-selected="true"] {
                background: \(gradient(look.selected)) !important; color: #fff !important;
            }
            """
    }

    /// Puts the style on a page, also when the theme changes while it is open.
    @MainActor static var script: String {
        let text = (try? String(data: JSONEncoder().encode(style), encoding: .utf8)) ?? "\"\""
        // Somebody who hasn't watched anything yet gets nothing at Home.
        return """
            (() => {
                const begin = times => {
                    if (location.pathname === '/' && document.querySelector('ytm-feed-nudge-renderer')) {
                        location.replace('/results?search_query=popular+videos+this+week');
                    } else if (times) setTimeout(() => begin(times - 1), 500);
                };
                if (!document.getElementById('ios-qemu')) begin(12);
                const style = document.getElementById('ios-qemu') || document.documentElement.appendChild(document.createElement('style'));
                style.id = 'ios-qemu';
                style.textContent = \(text);
            })();
            """
    }
}

/// The bar at the top, as in the old app: the way back, and what to search for
struct YouTubeTopBar: View {
    let tab: YouTubeApp.Tab
    let page: YouTubePage
    @State private var words = ""

    var body: some View {
        let look = Classic.look
        HStack(spacing: 8) {
            if page.canGoBack {
                Button { page.view.goBack() } label: {
                    if look.isFlat {
                        Image(systemName: "chevron.left").font(.system(size: 20, weight: .medium)).foregroundStyle(Classic.detail)
                    } else {
                        Text("Back").font(.custom("HelveticaNeue-Bold", fixedSize: 12)).foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.5), radius: 0, y: -1).padding(.leading, 15).padding(.trailing, 9)
                    }
                }
                .buttonStyle(BarButtonStyle(shape: BackArrow(), colors: look.back)).accessibilityLabel("Back")
            }
            if tab == .search { field } else {
                Text(tab == .home ? "YouTube" : tab.title)
                    .font(.custom(look.isFlat ? "HelveticaNeue-Medium" : "HelveticaNeue-Bold", fixedSize: look.isFlat ? 17 : 20))
                    .foregroundStyle(look.isFlat ? Classic.text : .white)
                    .shadow(color: .black.opacity(look.isFlat ? 0 : 0.5), radius: 0, y: -1)
                    .frame(maxWidth: .infinity).padding(.trailing, page.canGoBack ? 52 : 0)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .padding(.horizontal, 6).frame(height: 44)
        .background {
            Classic.gradient(look.bar).overlay(alignment: .top) { Color.white.opacity(look.isFlat ? 0 : 0.35).frame(height: 1) }
                .overlay(alignment: .bottom) { Classic.color(look.barLine).frame(height: look.isFlat ? 0.5 : 1) }
        }
        .overlay(alignment: .bottom) { if page.isLoading { ProgressView().controlSize(.mini).padding(4).opacity(0) } }
    }

    private var field: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(white: 0.5))
            TextField("Search", text: $words).font(.custom("HelveticaNeue", fixedSize: 15)).foregroundStyle(.black)
                .autocorrectionDisabled().submitLabel(.search).onSubmit { page.search(words) }
            if !words.isEmpty {
                Button { words = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color(white: 0.6)) }
                    .buttonStyle(.plain).accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 10).frame(height: 30)
        .background {
            Capsule().fill(.white).overlay {
                // The field lies a little deeper than the bar.
                Capsule().stroke(.black.opacity(0.35), lineWidth: 2).blur(radius: 1).offset(y: 1).mask(Capsule())
            }
        }
        .overlay { Capsule().strokeBorder(.black.opacity(0.35), lineWidth: 1) }
    }
}
