import SwiftUI
import WebKit

/// 稿件删除由官方页面完成短信 / 人机验证；只有目标稿件的成功响应才更新本地。
struct VideoDeletionSheet: View {
    let card: VideoCard
    @Environment(SessionStore.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?
    @State private var reloadID = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                Text("请在下方官方稿件管理中找到此视频，点击删除并完成验证。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text(card.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    .textSelection(.enabled)
                if let failure {
                    Text(failure).font(.footnote).foregroundStyle(.red)
                    Button("重新加载") { self.failure = nil; reloadID += 1 }
                }
                if let mid = card.owner?.mid, OwnedContentDeletion.owns(mid, session: session) {
                    CreatorDeletionWebView(card: card, mid: mid, onDeleted: {
                        guard session.mid == mid else { return }
                        // 先请求关闭管理页，再收起正在播放的同一稿件。
                        dismiss()
                        OwnedContentDeletion.shared.confirmedVideo(card)
                        ToastCenter.shared.show("视频稿件已删除")
                    }, onFailure: { failure = $0 })
                    .id(reloadID)
                } else {
                    ContentUnavailableView("登录账号已变化", systemImage: "person.crop.circle.badge.exclamationmark")
                }
            }
            .padding(.top, 8)
            .navigationTitle("删除自己的视频")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("复制 BV 号") { UIPasteboard.general.string = card.bvid }
                        .disabled(card.bvid.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) { Button("关闭") { dismiss() } }
            }
        }
        .onChange(of: session.mid) { _, _ in dismiss() }
    }
}

private struct CreatorDeletionWebView: UIViewRepresentable {
    let card: VideoCard
    let mid: Int
    var onDeleted: () -> Void
    var onFailure: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(aid: card.id, mid: mid, onDeleted: onDeleted, onFailure: onFailure)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        configuration.userContentController.add(context.coordinator, name: "archiveDeleted")
        configuration.userContentController.addUserScript(WKUserScript(source: Self.observer, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.customUserAgent = BiliClient.userAgent
        let coordinator = context.coordinator
        coordinator.startTask = Task { @MainActor [weak view, weak coordinator] in
            guard let view, let coordinator else { return }
            let url = URL(string: "https://member.bilibili.com/platform/upload-manager/article")!
            let cookies = HTTPCookieStorage.shared.cookies(for: url) ?? []
            guard cookies.first(where: { $0.name == "DedeUserID" })?.value == String(mid),
                  cookies.contains(where: { $0.name == "SESSDATA" && !$0.value.isEmpty }) else {
                coordinator.onFailure("登录已失效，请重新登录后再试")
                return
            }
            for cookie in cookies { await view.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) }
            guard !Task.isCancelled else { return }
            view.load(URLRequest(url: url))
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.onDeleted = onDeleted
        context.coordinator.onFailure = onFailure
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.startTask?.cancel()
        coordinator.verificationTask?.cancel()
        view.stopLoading()
        view.navigationDelegate = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: "archiveDeleted")
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency WKScriptMessageHandler, @preconcurrency WKNavigationDelegate {
        let aid: Int
        let mid: Int
        var onDeleted: () -> Void
        var onFailure: (String) -> Void
        var startTask: Task<Void, Never>?
        var verificationTask: Task<Void, Never>?
        private var finished = false

        init(aid: Int, mid: Int, onDeleted: @escaping () -> Void, onFailure: @escaping (String) -> Void) {
            self.aid = aid; self.mid = mid; self.onDeleted = onDeleted; self.onFailure = onFailure
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard !finished, verificationTask == nil, message.frameInfo.isMainFrame,
                  message.frameInfo.securityOrigin.protocol == "https",
                  message.frameInfo.securityOrigin.host == "member.bilibili.com",
                  let raw = message.body as? String, Int(raw) == aid, let view = message.webView else { return }
            verificationTask = Task { @MainActor [weak self, weak view] in
                guard let self, let view else { return }
                defer { verificationTask = nil }
                let cookies = await view.configuration.websiteDataStore.httpCookieStore.allCookies()
                guard !Task.isCancelled,
                      cookies.contains(where: { $0.name == "DedeUserID" && $0.value == String(mid) }) else { return }
                finished = true
                onDeleted()
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { onFailure("页面加载失败：\(error.localizedDescription)") }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { onFailure("页面加载失败：\(error.localizedDescription)") }
        }
    }

    // 仅观察官方删除请求，不触发删除、不读取或传出 Cookie、不修改原响应。
    private static let observer = #"""
    (() => {
      function parseTargetUrl(value) {
        try {
          const u = new URL(value, location.href);
          return u.origin === 'https://member.bilibili.com' && u.pathname === '/x/web/archive/delete' ? u : null;
        } catch (_) { return null; }
      }
      function normalizeAid(value) {
        if (typeof value === 'number') {
          return Number.isSafeInteger(value) && value > 0 ? String(value) : null;
        }
        if (typeof value === 'string') {
          if (!/^[1-9]\d*$/.test(value)) return null;
          const n = Number(value);
          return Number.isSafeInteger(n) && String(n) === value ? value : null;
        }
        return null;
      }
      function extractEntriesAid(values) {
        if (values.length === 0) return { state: 'absent' };
        if (values.length > 1) return { state: 'invalid' };
        const normalized = normalizeAid(values[0]);
        return normalized ? { state: 'valid', value: normalized } : { state: 'invalid' };
      }
      function countTopLevelJsonKey(text, key) {
        let depth = 0, count = 0, i = 0, n = text.length;
        while (i < n) {
          const ch = text[i];
          if (ch === '"') {
            const start = i++;
            while (i < n) {
              if (text[i] === '\\') { i += 2; continue; }
              if (text[i] === '"') { i++; break; }
              i++;
            }
            if (depth === 1) {
              let j = i;
              while (j < n && (text[j] === ' ' || text[j] === '\t' || text[j] === '\n' || text[j] === '\r')) j++;
              if (text[j] === ':' && JSON.parse(text.slice(start, i)) === key) count++;
            }
            continue;
          }
          if (ch === '{' || ch === '[') depth++;
          else if (ch === '}' || ch === ']') depth--;
          i++;
        }
        return count;
      }
      function extractStringBodyAid(text) {
        const trimmed = text.trim();
        if (!trimmed) return { state: 'absent' };
        if (trimmed[0] === '{') {
          let parsed;
          try { parsed = JSON.parse(trimmed); } catch (_) { return { state: 'invalid' }; }
          if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) return { state: 'invalid' };
          const keyCount = countTopLevelJsonKey(trimmed, 'aid');
          if (keyCount === 0) return { state: 'absent' };
          if (keyCount > 1) return { state: 'invalid' };
          const normalized = normalizeAid(parsed.aid);
          return normalized ? { state: 'valid', value: normalized } : { state: 'invalid' };
        }
        return extractEntriesAid(new URLSearchParams(text).getAll('aid'));
      }
      function extractBodyAid(body) {
        if (body == null) return { state: 'absent' };
        if (typeof FormData === 'function' && body instanceof FormData) {
          return extractEntriesAid(body.getAll('aid'));
        }
        if (typeof URLSearchParams === 'function' && body instanceof URLSearchParams) {
          return extractEntriesAid(body.getAll('aid'));
        }
        if (typeof body === 'string') {
          return extractStringBodyAid(body);
        }
        if (typeof TextDecoder === 'function' && (Object.prototype.toString.call(body) === '[object ArrayBuffer]' || ArrayBuffer.isView(body))) {
          return extractStringBodyAid(new TextDecoder().decode(body));
        }
        return { state: 'absent' };
      }
      function extractFetchBodyAid(input, init) {
        if (init?.body !== undefined) {
          if (typeof Blob === 'function' && init.body instanceof Blob) {
            return init.body.text().then(extractStringBodyAid, () => ({ state: 'invalid' }));
          }
          return Promise.resolve(extractBodyAid(init.body));
        }
        if (typeof Request === 'function' && input instanceof Request) {
          try {
            const clone = input.clone();
            const ct = (clone.headers.get('content-type') || '').toLowerCase();
            if (ct.includes('multipart/form-data')) {
              return clone.formData().then(extractBodyAid, () => ({ state: 'invalid' }));
            }
            return clone.text().then(extractStringBodyAid, () => ({ state: 'invalid' }));
          } catch (_) {
            return Promise.resolve({ state: 'invalid' });
          }
        }
        return Promise.resolve({ state: 'absent' });
      }
      function resolveAid(queryAid, bodyAid) {
        if (queryAid.state === 'invalid' || bodyAid.state === 'invalid') return null;
        if (queryAid.state === 'valid' && bodyAid.state === 'valid') {
          return queryAid.value === bodyAid.value ? queryAid.value : null;
        }
        if (queryAid.state === 'valid') return queryAid.value;
        if (bodyAid.state === 'valid') return bodyAid.value;
        return null;
      }
      function report(id, result) {
        const normalized = normalizeAid(id);
        if (normalized && result && typeof result === 'object' && result.code === 0) {
          window.webkit.messageHandlers.archiveDeleted.postMessage(normalized);
        }
      }
      const fetchOriginal = window.fetch;
      window.fetch = function(input, init) {
        const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input?.url;
        const parsedUrl = parseTargetUrl(url);
        const relevant = Boolean(parsedUrl) && String(init?.method || input?.method || 'GET').toUpperCase() === 'POST';
        const queryAid = relevant ? extractEntriesAid(parsedUrl.searchParams.getAll('aid')) : null;
        const bodyAidPromise = relevant ? extractFetchBodyAid(input, init) : null;
        const result = fetchOriginal.apply(this, arguments);
        if (relevant) {
          result.then(async response => {
            if (!response || !response.ok) return;
            const snapshot = response.clone();
            const [bodyAid, payload] = await Promise.all([bodyAidPromise, snapshot.json()]);
            const id = resolveAid(queryAid, bodyAid);
            if (id) report(id, payload);
          }).catch(() => {});
        }
        return result;
      };
      const open = XMLHttpRequest.prototype.open;
      const send = XMLHttpRequest.prototype.send;
      const abort = XMLHttpRequest.prototype.abort;
      const targets = new WeakMap();
      XMLHttpRequest.prototype.open = function(method, url) {
        const previous = targets.get(this);
        if (previous?.listener) this.removeEventListener('load', previous.listener);
        const parsedUrl = String(method).toUpperCase() === 'POST' ? parseTargetUrl(url) : null;
        targets.set(this, parsedUrl ? { relevant: true, queryAid: extractEntriesAid(parsedUrl.searchParams.getAll('aid')) } : { relevant: false });
        return open.apply(this, arguments);
      };
      if (typeof abort === 'function') {
        XMLHttpRequest.prototype.abort = function() {
          const previous = targets.get(this);
          if (previous?.listener) this.removeEventListener('load', previous.listener);
          targets.delete(this);
          return abort.apply(this, arguments);
        };
      }
      XMLHttpRequest.prototype.send = function(body) {
        const target = targets.get(this);
        if (target?.listener) {
          this.removeEventListener('load', target.listener);
          target.listener = null;
        }
        if (target?.relevant) {
          const id = resolveAid(target.queryAid, extractBodyAid(body));
          if (id) {
            let handled = false;
            const listener = () => {
              if (handled || targets.get(this) !== target) return;
              handled = true;
              target.listener = null;
              try {
                if (this.status >= 200 && this.status < 300) {
                  report(id, this.responseType === 'json' ? this.response : JSON.parse(this.responseText));
                }
              } catch (_) {}
            };
            target.listener = listener;
            this.addEventListener('load', listener, { once: true });
          }
        }
        return send.apply(this, arguments);
      };
    })();
    """#
}
