import WebKit

/// T3 doesn't expose an embed route. Keep the nightly-specific layout hooks here.
/// The app still owns the live editor, timeline, dialogs, asset frames and routing.
enum WebChatPage {
    // The first click back from the app underneath should operate the composer.
    private final class ChatWebView: WKWebView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    @MainActor
    static func makeWebView(frame: NSRect, handler: WKScriptMessageHandler) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let scripts = configuration.userContentController
        scripts.add(handler, contentWorld: .defaultClient, name: "panel")
        scripts.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentEnd,
                                           forMainFrameOnly: true, in: .defaultClient))
        let web = ChatWebView(frame: frame, configuration: configuration)
        web.underPageBackgroundColor = .clear
        // On macOS, underPageBackgroundColor only covers the overscroll area.
        if web.responds(to: NSSelectorFromString("_setDrawsBackground:")) {
            web.setValue(false, forKey: "drawsBackground")
        }
        web.autoresizingMask = [.width, .height]
        return web
    }

    private static let script = #"""
    (() => {
      const style = document.createElement('style');
      style.textContent = `
        body:has([data-chat-column]) [data-sidebar-control],
        body:has([data-chat-column]) [data-slot="sidebar"],
        [data-chat-column] > header { display: none !important }
        .chat-composer-lane :is([data-chat-composer-stack], [data-slot="composer-shell"], [data-chat-composer-form]) {
          max-width: none !important;
        }
        [data-chat-column] { --chat-header-height: 0px !important }
        /* The draft and its conversation occupy the same strip of the
           transparent canvas, including after a drag to a screen edge. */
        :root {
          --quick-gutter: max(16px, (100vw - var(--quick-width, 560px)) / 2);
          --quick-left-inset: calc(var(--quick-gutter) + var(--quick-shift, 0px));
          --quick-right-inset: calc(var(--quick-gutter) - var(--quick-shift, 0px));
        }
        [data-quick-compact] [data-chat-column] { --workspace-titlebar-scroll-fade-height: 14px }
        [data-quick-compact] .messages-timeline-scroll {
          padding-inline: 14px !important;
          max-height: var(--quick-limit);
        }
        [data-quick-compact] .chat-composer-lane { padding-inline: 0 !important }
        [data-quick-compact] [data-slot="sidebar-inset"] > .bg-background,
        [data-quick-compact] [data-workspace-area="conversation"] {
          background: var(--card) !important;
        }
        /* Only the top edge moves. The editor is the bottom of the same
           surface, separated from the transcript by a single hairline. */
        [data-quick-compact] [data-slot="composer-host"] {
          background: var(--card);
          border-radius: 0;
          box-shadow: inset 0 1px color-mix(in srgb, var(--foreground) 10%, transparent);
        }
        [data-quick-compact] [data-slot="composer-shell"]::before { display: none }
        [data-quick-compact] [data-message-role] { padding-bottom: 4px }
        [data-quick-compact] .legend-list-content-container > div > div > .overflow-clip >
            [aria-hidden="true"]:empty:last-child { height: 4px }

        [data-chat-composer-surface], [data-chat-composer-body] { cursor: grab }
        [data-chat-composer-surface] [contenteditable] { cursor: text }

        [data-quick-update] {
          position: absolute;
          z-index: 11;
          left: 46px;
          bottom: 13px;
          display: grid;
          place-items: center;
          width: 24px;
          height: 24px;
          padding: 0;
          border: 0;
          border-radius: 50%;
          --update-surface: var(--sidebar-control-surface, var(--card));
          background: var(--update-surface);
          color: var(--sidebar-foreground, var(--foreground));
          cursor: pointer;
          pointer-events: auto;
        }
        [data-quick-draft] [data-quick-update] {
          left: 14px; top: -32px; bottom: auto;
          box-shadow: 0 1px 5px #0002, 0 0 0 1px #8883;
        }
        [data-quick-update]:enabled:hover { --update-surface: var(--sidebar-row-hover, var(--card)) }
        [data-quick-update]:focus-visible { outline: 2px solid var(--ring); outline-offset: 1px }
        [data-quick-update]:disabled { cursor: progress }
        [data-quick-update]:enabled:active { scale: .96 }
        [data-quick-update="download"]::after, [data-quick-update] .quick-check {
          position: absolute;
          border-radius: 50%;
          background: currentColor;
          box-shadow: 0 0 0 1.5px var(--update-surface);
        }
        [data-quick-update="download"]::after {
          content: '';
          top: 3px; right: 3px;
          width: 5px; height: 5px;
        }
        [data-quick-update] .quick-check {
          bottom: 2px; right: 2px;
          padding: 1px;
          stroke: var(--update-surface);
        }
        [data-quick-update="downloading"]::after {
          content: '';
          position: absolute;
          inset: 1px;
          border-radius: 50%;
          border: 1.5px solid color-mix(in srgb, currentColor 22%, transparent);
          border-top-color: currentColor;
        }
        @keyframes quick-update-spin { to { transform: rotate(1turn) } }
        @media (prefers-reduced-motion: no-preference) {
          [data-quick-update] { transition: scale 100ms ease-out, background-color 100ms ease-out }
          [data-quick-update="downloading"]::after { animation: quick-update-spin .85s linear infinite }
        }
        /* The transparent part of the window gives T3's portals room to position
           themselves. Keep both the viewport and the trigger stationary. */
        html:has([data-chat-column]), body:has([data-chat-column]),
        [data-quick-draft] [data-slot="sidebar-inset"] > .bg-background,
        [data-quick-draft] [data-workspace-area="conversation"],
        [data-quick-draft] [data-slot="sidebar-inset"] {
          background: transparent !important;
        }
        /* During a turn LegendList pads the list to keep the newest user
           message at the top. That space isn't part of the conversation. */
        .messages-timeline-scroll > .legend-list-content-container {
          min-height: 0 !important;
          padding-bottom: 0 !important;
        }
        /* Anchoring also moves the composer inset out of T3's footer into
           the padding and a trailing spacer. Keep it in the footer throughout. */
        .legend-list-content-container > [aria-hidden="true"]:empty:last-child {
          display: none !important;
        }
        .legend-list-content-container > div > div > .overflow-clip >
            [aria-hidden="true"][style]:nth-last-child(2) {
          min-height: var(--quick-composer-inset);
        }
        /* Keep the scroll viewport at its full size so the virtualizer never
           has to relayout or adjust scrollTop on animation frames. */
        [data-quick-compact] [data-slot="sidebar-inset"] {
          margin-left: var(--quick-left-inset);
          margin-right: var(--quick-right-inset);
          width: auto;
          clip-path: inset(var(--quick-start) 0 var(--quick-end) round 18px);
        }
        [data-quick-compact] [data-chat-column] { overflow: clip }
        [data-quick-compact] :is([data-workspace-area="conversation"], .chat-banner-lane) {
          translate: 0 var(--quick-start);
        }
        [data-quick-compact] [data-chat-composer-overlay] {
          translate: 0 calc(-1 * var(--quick-end));
        }
        /* Translucent popups otherwise show the controls and desktop through their text. */
        :is([data-quick-draft], [data-quick-compact]) .dropdown-glass { background: var(--card) !important }
        /* Place the outer portal instantly. Animate only its contents, so a
           collision flip never sweeps a menu through the editor. */
        [data-quick-side] {
          transform: none !important;
          transition: none !important;
          inset: auto !important;
          left: var(--quick-left) !important;
          --available-height: var(--quick-room) !important;
          max-height: var(--quick-room) !important;
        }
        [data-quick-side="above"] { bottom: var(--quick-offset) !important }
        [data-quick-side="below"] { top: var(--quick-offset) !important }
        [data-quick-side] > .dropdown-glass {
          max-height: var(--quick-room);
          transform-origin: var(--quick-origin);
        }
        [data-quick-side] [data-slot="popover-popup"] {
          inset: 0 auto auto 0 !important;
          position: relative !important;
        }
        /* Reserve the branch list's space while T3 loads the local refs. */
        [data-quick-refs] [data-slot="combobox-popup"] {
          min-height: min(16.5rem, calc(var(--quick-room) - 2px));
        }
        @media (prefers-reduced-motion: no-preference) {
          :is([data-slot="menu-popup"], [data-slot="popover-popup"],
              [data-slot="combobox-positioner"] > .dropdown-glass) {
            transition: opacity 95ms ease-out, scale 125ms cubic-bezier(.2,.8,.2,1) !important;
          }
          :is([data-slot="menu-popup"], [data-slot="popover-popup"]):is([data-starting-style], [data-ending-style]),
          [data-slot="combobox-positioner"] > .dropdown-glass:has([data-slot="combobox-popup"]:is([data-starting-style], [data-ending-style])) {
            opacity: 0;
            scale: .98;
          }
          /* Base UI waits for the popup itself before unmounting its shell. */
          [data-slot="combobox-popup"] { transition: opacity 85ms ease-out !important }
          [data-slot="combobox-popup"][data-ending-style] { opacity: 0 }
        }
        [data-quick-draft] [data-chat-composer-overlay] {
          justify-content: flex-start;
          padding: 0 0 \#(WebChatPlacement.inset)px;
          --quick-surface: var(--card);
          --quick-shadow: 0 2px 6px #0002, 0 6px 20px #0002;
        }
        /* Shrink the spacer in the same layout pass as the growing editor.
           Leave room above it for the project chip, even on a small screen. */
        [data-quick-draft] [data-chat-composer-overlay]::before {
          content: "";
          flex: 0 1 var(--quick-top, 420px);
          min-height: \#(WebChatPlacement.minimumTop)px;
        }
        [data-quick-draft] .chat-composer-lane {
          flex: none;
          margin-top: 0;
          /* Redistribute the transparent gutters without resizing the editor. */
          padding-left: var(--quick-left-inset) !important;
          padding-right: var(--quick-right-inset) !important;
        }
        /* The panel already respects the Dock. T3's page spacer would add
           another 16–20px below the floating footer. */
        [data-chat-composer-stack] [class*="safe-area-inset-bottom"]:empty:last-child {
          display: none !important;
        }
        [data-quick-draft] [data-slot="composer-host"] {
          background: var(--quick-surface);
          border-radius: 18px;
          box-shadow: var(--quick-shadow), 0 0 0 1px #8883;
        }
        [data-chat-composer-stack] [data-slot="composer-host"]::before,
        [data-chat-composer-stack] [data-slot="composer-host"]::after,
        [data-chat-composer-stack] [data-chat-composer-main-surface]::after {
          display: none;
        }
        /* Keep the draft's editor spacing when the conversation opens. */
        [data-chat-composer-stack] [data-chat-composer-body] { padding-block: 12px 9px }
        [data-chat-composer-stack] [data-testid="composer-editor"] {
          min-height: 30px;
          max-height: min(13rem, 100vh - 180px);
        }
        [data-chat-composer-stack] [data-chat-composer-body] .text-placeholder {
          color: var(--foreground);
          opacity: .8;
        }
        [data-chat-composer-stack] [data-chat-composer-surface] > :last-child { padding-bottom: 6px }
        [data-chat-composer-stack] [data-chat-composer-surface] button[type="submit"] {
          width: 26px;
          height: 26px;
          transition-property: background-color, color, scale;
        }

        /* Reuse the real buttons, including T3's focus, search and keyboard handlers. */
        [data-quick-draft] [data-chat-composer-stack] > :has([data-draft-project-trigger]) {
          padding-inline: 14px;
          pointer-events: none;
        }
        [data-quick-draft] [data-chat-composer-stack] > :has([data-draft-project-trigger]) > div {
          padding-bottom: 8px;
        }
        [data-quick-draft] [data-chat-composer-stack] h1:not(:has([data-draft-project-trigger])),
        [data-quick-draft] h1:has([data-draft-project-trigger]) > span:first-child { display: none }
        [data-quick-draft] :is(h1, p):has([data-draft-project-trigger]) {
          margin: 0;
          height: 24px;
          align-items: flex-end;
          justify-content: flex-end;
        }
        [data-quick-draft] :is([data-draft-project-trigger], [data-slot="composer-context-strip"] button) {
          height: 24px;
          border-radius: 7px;
          padding: 0 10px;
          gap: 5px;
          border: 0;
          background: var(--quick-surface);
          color: var(--foreground);
          font-size: 13px;
          font-weight: 500;
          line-height: 1;
          box-shadow: 0 1px 5px #0003, 0 0 0 1px #8883;
          pointer-events: auto;
          transition: none;
        }
        [data-quick-draft] :is([data-draft-project-trigger], [data-slot="composer-context-strip"] button):is(:hover, [aria-expanded="true"]) {
          background: color-mix(in srgb, var(--quick-surface), var(--foreground) 12%);
          text-decoration: none;
        }
        [data-quick-draft] [data-draft-project-trigger] {
          max-width: min(320px, 60vw);
          vertical-align: top;
        }
        [data-quick-draft] [data-draft-project-trigger]::before,
        [data-quick-draft] [data-draft-project-trigger]::after {
          content: '';
          flex: none;
          width: 13px;
          height: 13px;
          background: currentColor;
          mask: center / contain no-repeat url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24' fill='none' stroke='black' stroke-width='2' stroke-linejoin='round'%3E%3Cpath d='M3 5a2 2 0 0 1 2-2h5l3 4h6a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2Z'/%3E%3C/svg%3E");
        }
        [data-quick-draft] [data-draft-project-trigger]::after {
          width: 10px;
          margin-left: 2px;
          mask-image: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 12 12' fill='none' stroke='black' stroke-width='1.5' stroke-linecap='round' stroke-linejoin='round'%3E%3Cpath d='m2 4 4 4 4-4'/%3E%3C/svg%3E");
        }

        /* T3 exposes 'start without a project' separately from the picker. */
        [data-quick-draft] div:has(> div > h1 [data-draft-project-trigger]) {
          flex-direction: row-reverse;
          align-items: center;
          gap: 6px;
          width: fit-content;
          margin-right: 0;
          pointer-events: auto;
        }
        [data-quick-draft] div:has(> h1 [data-draft-project-trigger]) { width: auto }
        [data-quick-draft] div:has(> h1 [data-draft-project-trigger]) + p {
          width: auto;
          margin: 0;
        }
        [data-quick-draft] div:has(> h1 [data-draft-project-trigger]) + p button {
          width: 24px;
          height: 24px;
          justify-content: center;
          border-radius: 7px;
          font-size: 0;
          background: var(--quick-surface);
          color: var(--foreground);
          box-shadow: 0 1px 5px #0003;
          /* A hidden clear button must also leave the native hit region.
             ResizeObserver tracks the change when the project is hovered. */
          display: none;
        }
        [data-quick-draft] div:has(> div > h1 [data-draft-project-trigger]):is(:hover, :focus-within) p button {
          display: inline-flex;
        }
        [data-quick-draft] div:has(> h1 [data-draft-project-trigger]) + p button::before {
          content: '';
          width: 12px;
          height: 12px;
          background: linear-gradient(45deg, transparent 45%, currentColor 46% 54%, transparent 55%),
                      linear-gradient(-45deg, transparent 45%, currentColor 46% 54%, transparent 55%);
        }
        /* Permissions is also available in the model picker. Leave workspace
           and branch triggers (and the picker's own menu) intact. */
        [data-quick-draft] [data-slot="composer-context-strip"] >
          button[data-composer-context-control]:has(svg[class*="lucide-shield"]) {
          display: none;
        }
        [data-quick-draft] [data-slot="composer-context-strip"]:has(> button svg[class*="lucide-shield"]):not(:has(
          button:not([data-composer-context-control]), button[data-composer-shortcut]
        )) { padding-top: 0 }
        [data-quick-draft] [data-slot="composer-context-strip"] {
          background: transparent;
          overflow: visible;
          gap: 6px;
          padding-inline: 14px;
          justify-content: flex-start !important;
          box-shadow: none;
          backdrop-filter: none;
        }
        [data-quick-draft] [data-slot="composer-context-strip"] > * {
          margin-inline-start: 0 !important;
          flex-grow: 0 !important;
        }
        /* Keep one T3 worktree control at all container widths. */
        [data-quick-draft] [data-slot="composer-context-strip"] > .contents { display: contents !important }
        [data-quick-draft] [data-slot="composer-context-strip"] > .hidden { display: none !important }
        [data-quick-draft] [data-slot="composer-context-strip"]::before,
        [data-quick-draft] [data-slot="composer-context-strip"]::after { display: none }
      `;
      document.head.append(style);
      const send = value => window.webkit.messageHandlers.panel.postMessage(value);
      const editor = () => document.querySelector('[data-testid="composer-editor"]');
      // The model picker can stay mounted after closing, with its nested
      // search input still marked data-popup-open. Ignore the whole closed tree.
      const popup = () => document.querySelector(`
        :is([data-popup-open], [role="dialog"][data-open], [role="menu"][data-open],
            [role="listbox"], [data-slot="popover-popup"][data-open],
            [data-chat-composer-form] [aria-expanded="true"]):not([hidden], [hidden] *, [data-closed], [data-closed] *)
      `);
      window.focusComposer = () => {
        if (!popup()) editor()?.focus({ preventScroll: true });
      };
      window.newChat = () => {
        // Shift-click is T3's "new thread in current project" action. The
        // sidebar also exists in projectless chats and translated clients.
        const button = document.querySelector('button[data-slot="sidebar-menu-button"]:has(.lucide-square-pen)');
        if (!button) { location.assign('/'); return; }
        button.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, shiftKey: true }));
        requestAnimationFrame(window.focusComposer);
      };
      const isEmpty = field => !field.textContent && !field.querySelector('[contenteditable=false]');
      // T3 has no send event. Count a send when the editor empties right after
      // Return or the send button, without reading or passing on what it held.
      let sendAttempt = null;
      function noteSend() {
        const input = editor();
        if (input && !isEmpty(input) && !popup()) sendAttempt = { input, until: performance.now() + 3000 };
      }
      window.addEventListener('keydown', event => {
        if (event.key === 'Enter' && !event.shiftKey && !event.altKey && !event.ctrlKey && !event.repeat && !event.isComposing &&
            event.keyCode !== 229 && editor()?.contains(event.target)) noteSend();
      }, true);
      // T3 can handle the button directly and prevent the native form submit.
      window.addEventListener('click', event => {
        if (event.target.closest?.('[data-chat-composer-form] button:is([type="submit"], [data-chat-composer-transition-actions])')) noteSend();
      }, true);
      window.addEventListener('submit', event => {
        if (event.target.matches('[data-chat-composer-form]')) noteSend();
      }, true);

      // Only grab unused space. Preserve text selection, files, menus and other
      // interactive elements, even when they are nested inside the composer.
      function canDrag({ target, clientX, clientY }) {
        if (!target.closest('[data-chat-column]') || popup()) return false;
        if (root.hasAttribute('data-quick-draft')) {
          // A press just outside the card lands on a transparent spacer.
          const card = draftRect?.card;
          const margin = \#(QuickChatPanel.mouseTolerance);
          if (!card || clientX < card.left - margin || clientX > card.right + margin ||
              clientY < card.top - margin || clientY > card.bottom + margin) return false;
        }
        if (target.closest('button, a, input, select, textarea, label, summary, [draggable="true"], ' +
                           '[role="button"], [role="slider"], [role="combobox"], [role="link"], ' +
                           '[role="menuitem"], [role="option"], [role="separator"]')) return false;
        const field = target.closest('[contenteditable], [role="textbox"]');
        if (field) return field === editor() && isEmpty(field);
        if (target.closest('[data-chat-composer-surface]')) return true;
        return !target.closest('p, pre, code, li, table, img, video, canvas, svg') &&
               !Array.from(target.childNodes).some(n => n.nodeType === Node.TEXT_NODE && n.data.trim());
      }
      window.addEventListener('pointerdown', event => {
        if (!event.isTrusted || event.button !== 0 || event.ctrlKey || !canDrag(event)) return;
        // WebKit may receive several moves before AppKit gets the drag message.
        // Cancel the selection gesture at its source, only on a draggable gap.
        event.preventDefault();
        if (editor()?.contains(event.target)) window.focusComposer();
        send('drag');
      }, true);

      const root = document.documentElement;
      const reduced = matchMedia('(prefers-reduced-motion: reduce)');
      let previous = '', stack, field, fieldHeight, draftRect, growth, lastLayout;
      const update = document.createElement('button');
      update.type = 'button';
      function placeUpdate() {
        if (!stack || !update.dataset.quickUpdate) return;
        // The checkout strip below the host varies in height and can disappear.
        const host = stack.querySelector('[data-slot="composer-host"]') || stack;
        if (update.parentElement !== host) host.append(update);
      }
      update.addEventListener('click', event => {
        if (event.isTrusted && !update.disabled) send('quickUpdate');
      });
      window.quickUpdate = (action, label) => {
        if (!action) {
          update.remove();
          delete update.dataset.quickUpdate;
          return;
        }
        update.dataset.quickUpdate = action;
        update.title = label;
        update.setAttribute('aria-label', label);
        update.disabled = action === 'downloading';
        const path = action === 'restart'
          ? 'M21 12a9 9 0 1 1-9-9c2.52 0 4.93 1 6.74 2.74L21 8 M21 3v5h-5'
          : 'M12 15V3 M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4 M7 10l5 5 5-5';
        update.innerHTML = `<svg aria-hidden="true" width="14" height="14" viewBox="0 0 24 24"
            fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
            <path d="${path}"/></svg>` + (action === 'restart'
          ? '<svg aria-hidden="true" class="quick-check" width="9" height="9" viewBox="0 0 24 24" fill="none" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"><path d="M20 6 9 17l-5-5"/></svg>'
          : '');
        placeUpdate();
      };
      // Reflow the actual timeline in a stable top-left coordinate space.
      // No portal measurements or hit-region changes during pointer tracking.
      let resizing = false;
      window.resizeTimeline = (width, size) => {
        if (!resizing) {
          resizing = true;
          cancelAnimationFrame(frame);
          frame = speed = 0;
          root.style.setProperty('--quick-left-inset', '0px');
          root.style.setProperty('--quick-start', '0px');
        }
        height = size;
        root.style.setProperty('--quick-right-inset', 'calc(100vw - ' + width + 'px)');
        root.style.setProperty('--quick-limit', size + 'px');
        root.style.setProperty('--quick-end', 'calc(100vh - ' + size + 'px)');
      };
      window.positionComposer = (top, shift = 0, width, size, gap) => {
        const finishing = resizing;
        if (finishing) {
          resizing = false;
          root.style.removeProperty('--quick-left-inset');
          root.style.removeProperty('--quick-right-inset');
        }
        lastLayout = undefined;
        root.style.setProperty('--quick-top', top + 'px');
        root.style.setProperty('--quick-shift', shift + 'px');
        if (width != null) root.style.setProperty('--quick-width', width + 'px');
        if (!root.hasAttribute('data-quick-draft')) {
          if (size != null) manualHeight = size;
          if (gap != null) bottomGap = gap;
          fitConversation();
        }
        if (finishing) measure();
        else if (root.hasAttribute('data-quick-draft')) layoutDraft();
        else if (lane) paintConversation();
      };

      // Only move the composer's own menus. T3 still handles focus, keyboard
      // navigation and submenus.
      function placeMenu() {
        const button = stack?.querySelector('button[aria-expanded="true"][aria-controls]');
        if (!button) return;
        const menu = document.getElementById(button.getAttribute('aria-controls'));
        const portal = menu?.closest('[data-slot$="-positioner"]');
        if (!portal || !portal.offsetWidth) return;
        const bounds = draftRect ?? stack.getBoundingClientRect();
        const anchor = button.getBoundingClientRect();
        const above = bounds.top - 16;
        const below = innerHeight - bounds.bottom - 16;
        const project = button.hasAttribute('data-draft-project-trigger');
        const footer = button.closest('[data-slot="composer-context-strip"]');
        const up = project ? above >= Math.min(220, below)
          : footer ? below < Math.min(180, above) : above > below;
        const room = up ? above : below;
        if (room < 128) {
          portal.removeAttribute('data-quick-side');
          return;
        }
        const width = portal.offsetWidth;
        const align = width >= bounds.width - 16 ? (innerWidth - width) / 2 :
          anchor.left < innerWidth / 2 ? anchor.left : anchor.right - width;
        const left = Math.round(Math.max(8, Math.min(innerWidth - width - 8, align)));
        const offset = up ? innerHeight - bounds.top + 8 : bounds.bottom + 8;
        portal.style.setProperty('--quick-left', left + 'px');
        portal.style.setProperty('--quick-offset', offset + 'px');
        portal.style.setProperty('--quick-room', Math.floor(room) + 'px');
        portal.style.setProperty('--quick-origin', (anchor.left + anchor.width / 2 - left) + 'px ' + (up ? 'bottom' : 'top'));
        portal.toggleAttribute('data-quick-refs', !!footer && button.dataset.slot === 'combobox-trigger');
        portal.dataset.quickSide = up ? 'above' : 'below';
      }

      // Only painted surfaces should intercept events. The stack, overlay and
      // context strip all contain transparent spacers, including between chips.
      let surfaces = new Set();
      function mouseRegions(host) {
        const next = new Set();
        if (host) {
          next.add(host);
          for (const el of stack.querySelectorAll(
            '[data-draft-project-trigger], [data-quick-update], [data-slot="composer-context-strip"] button, ' +
            'div:has(> h1 [data-draft-project-trigger]) + p button'
          )) next.add(el);
        }
        for (const el of document.querySelectorAll(
          '[data-slot$="-positioner"], [role="dialog"], [role="menu"], [role="listbox"], [data-slot$="-popup"]'
        )) {
          if (el.closest('[hidden], [data-closed], [role="tooltip"], [data-slot="tooltip-positioner"]')) continue;
          next.add(el.closest('[data-slot$="-positioner"]') || el);
        }
        for (const el of surfaces) if (!next.has(el)) resize.unobserve(el);
        const boxes = [];
        for (const el of next) {
          if (!surfaces.has(el)) resize.observe(el);
          const {x, y, width, height} = el.getBoundingClientRect();
          const style = getComputedStyle(el);
          if (!width || !height || style.visibility === 'hidden') continue;
          const radius = parseFloat(style.borderTopLeftRadius) || 0;
          boxes.push([x, y, width, height, radius]);
        }
        surfaces = next;
        return boxes;
      }

      function layoutDraft() {
        if (!stack) return;
        const height = Math.ceil(stack.getBoundingClientRect().height + \#(WebChatPlacement.inset));
        const host = stack.querySelector('[data-slot="composer-host"]') || stack;
        const card = host.getBoundingClientRect();
        const chip = stack.querySelector('[data-draft-project-trigger]');
        const strip = stack.querySelector('[data-slot="composer-context-strip"]');
        draftRect = { card, width: card.width,
          top: chip?.getBoundingClientRect().top ?? card.top,
          bottom: strip?.offsetHeight ? strip.getBoundingClientRect().bottom : card.bottom };
        placeMenu();
        reportLayout({ height, regions: mouseRegions(host) });
      }

      function reportLayout(layout) {
        layout.popup = !!popup();
        const key = JSON.stringify(layout);
        if (key !== lastLayout) {
          lastLayout = key;
          send(layout);
        }
      }

      let list, bottomGap = 0, manualHeight = 0, height = 0, target = 0, speed = 0, frame = 0, lastTime;
      let portals = [], lane;
      function measureLane() {
        root.toggleAttribute('data-quick-compact', true);
        lane = stack.closest('[data-slot="sidebar-inset"]')?.getBoundingClientRect();
      }
      function paintConversation() {
        // Anchor at the draft's lower edge until the chat reaches the top.
        const end = Math.min(innerHeight - height, bottomGap);
        const start = innerHeight - height - end;
        root.style.setProperty('--quick-start', start + 'px');
        root.style.setProperty('--quick-end', end + 'px');
        const regions = [[lane?.left ?? 0, start, lane?.width ?? innerWidth, height, 18], ...portals];
        reportLayout({ regions, moving: !!frame, composerHeight: stack.offsetHeight });
      }

      function advance(now) {
        // A critically damped spring keeps its velocity when another line
        // arrives mid-flight. Settle within a pixel in about 160ms.
        const dt = Math.max(0, now - lastTime) / 1000;
        lastTime = now;
        const distance = height - target;
        const frequency = 48;
        const rate = speed + frequency * distance;
        const decay = Math.exp(-frequency * dt);
        height = target + (distance + rate * dt) * decay;
        speed = (speed - frequency * rate * dt) * decay;
        if (Math.abs(height - target) < .25 && Math.abs(speed) < 12) {
          height = target;
          speed = frame = 0;
        } else {
          frame = requestAnimationFrame(advance);
        }
        paintConversation();
      }

      function fitConversation() {
        if (resizing || !list?.isConnected || !stack) return;
        measureLane();
        // Use the same visible height cap for automatic growth and manual sizing.
        // For a draft opened near the menu bar, allow room for a few lines.
        const limit = Math.min(innerHeight, \#(WebChatResize.heights.upperBound), manualHeight
          ? Math.max(manualHeight, stack.offsetHeight + 24)
          : Math.max(innerHeight - bottomGap, stack.offsetHeight + 200));
        root.style.setProperty('--quick-limit', limit + 'px');
        const overlay = stack.closest('[data-chat-composer-overlay]');
        const inset = stack.offsetHeight + (overlay ? parseFloat(getComputedStyle(overlay).paddingTop) : 0);
        list.style.setProperty('--quick-composer-inset', inset + 'px');
        // Read layout pixels, independent of fractional translations in flight.
        target = manualHeight ? limit : Math.min(limit, Math.max(list.offsetHeight, stack.offsetHeight + 24));
        if (manualHeight || !height || height > innerHeight || reduced.matches || document.hidden) {
          cancelAnimationFrame(frame);
          speed = frame = 0;
          height = target;
          paintConversation();
        } else if (target !== height && !frame) {
          lastTime = performance.now();
          frame = requestAnimationFrame(advance);
        }
      }
      function resetConversation() {
        if (list) resize.unobserve(list);
        list = undefined;
        cancelAnimationFrame(frame);
        frame = height = speed = bottomGap = manualHeight = 0;
        lane = undefined;
        portals = [];
        root.removeAttribute('data-quick-compact');
      }
      function layoutConversation() {
        if (draftRect) {
          bottomGap = Math.max(0, innerHeight - draftRect.card.bottom);
          height = draftRect.card.height;
          measureLane();
          draftRect = undefined;
          paintConversation();
        }
        placeMenu();
        if (!list?.isConnected) {
          if (list) resize.unobserve(list);
          list = document.querySelector('.messages-timeline-scroll > .legend-list-content-container');
          if (!list) {
            // Fall back to the full client if T3 uses a different timeline.
            if (height && document.querySelector('[data-timeline-root]')) {
              resetConversation();
              reportLayout({ regions: [], moving: false });
            }
            return;
          }
          resize.observe(list, { box: 'border-box' });
          fitConversation();
        }
        portals = mouseRegions();
        paintConversation();
      }
      window.addEventListener('resize', fitConversation);
      document.addEventListener('visibilitychange', fitConversation);

      const resize = new ResizeObserver(entries => {
        if (resizing) return;
        if (!root.hasAttribute('data-quick-draft')) {
          fitConversation();
          if (stack) layoutConversation();
          return;
        }
        for (const entry of entries) {
          if (entry.target !== field) continue;
          const height = entry.borderBoxSize[0].blockSize;
          const wrapper = field.parentElement;
          if (fieldHeight && height !== fieldHeight && !reduced.matches) {
            // T3's editor has negative margins. Animate the wrapper's actual
            // layout height so it doesn't snap back when the animation ends.
            const current = growth?.playState === 'running' ? wrapper.getBoundingClientRect().height : null;
            growth?.cancel();
            const target = wrapper.getBoundingClientRect().height;
            const from = current ?? target - (height - fieldHeight);
            growth = wrapper.animate([
              { height: from + 'px', overflow: 'clip' },
              { height: target + 'px', overflow: 'clip' }
            ], { duration: 115, easing: 'cubic-bezier(.2,.8,.2,1)' });
          }
          fieldHeight = height;
        }
        layoutDraft();
      });
      function measure() {
        if (resizing) return;
        const next = document.querySelector('[data-chat-composer-stack]');
        const input = editor();
        if (sendAttempt) {
          if (input !== sendAttempt.input || performance.now() >= sendAttempt.until) sendAttempt = null;
          else if (isEmpty(input)) {
            sendAttempt = null;
            send('sent');
          }
        }
        if (next !== stack || field !== input) {
          resize.disconnect();
          list = undefined;
          surfaces.clear();
          growth?.cancel();
          fieldHeight = undefined;
          stack = next;
          field = input;
          if (stack) resize.observe(stack);
          if (field) resize.observe(field);
        }
        if (!stack) {
          // A fresh T3 install offers Add Project and Start Without a Project
          // on the home screen. It has no editor until the user chooses one.
          if (previous !== 'home' && document.querySelector('[data-workspace-area="home"]')) {
            previous = 'home';
            resetConversation();
            root.removeAttribute('data-quick-draft');
            draftRect = undefined;
            send({ draft: false, ready: true });
          }
          return;
        }
        placeUpdate();
        const project = stack?.querySelector('[data-draft-project-trigger]');
        // The optimistic timeline arrives before T3 replaces the draft URL.
        // Switch on that render to avoid flashing a transparent conversation.
        const draft = !!project || (location.pathname.startsWith('/draft/') && !document.querySelector('[data-timeline-root]'));
        const clear = project?.closest('h1')?.parentElement.nextElementSibling?.querySelector('button');
        if (clear && !clear.title) clear.title = clear.textContent;
        const ready = !!input;
        const key = draft + ':' + ready;
        if (key !== previous) {
          previous = key;
          root.toggleAttribute('data-quick-draft', draft);
          if (draft) resetConversation();
          send({ draft, ready });
          lastLayout = undefined;
        }
        if (draft) layoutDraft();
        else layoutConversation();
      }
      new MutationObserver(measure).observe(document.body, {
        subtree: true, childList: true, attributes: true,
        attributeFilter: ['aria-expanded', 'aria-controls', 'data-open', 'data-closed', 'hidden', 'data-side']
      });
      measure();
    })();
    """#
}
