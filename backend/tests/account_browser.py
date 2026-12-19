"""Isolated UI fixtures for the account pages using the installed Chrome."""
import functools
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread

from playwright.sync_api import expect, sync_playwright

root = Path(__file__).resolve().parents[2]
backend = "https://earnest-greyhound-204.eu-west-1.convex.site"
output = root / "output" / "hum-account"

clerk_fixture = """
const append = Element.prototype.append;
Element.prototype.append = function (...elements) {
  const [element] = elements;
  if (this === document.head && element.src?.includes('@clerk/ui@1.47.2')) {
    window.__internal_ClerkUICtor = Object.assign(function () {}, { version: '1.47.2' });
    element.onload();
    return;
  }
  if (this !== document.head || !element.src?.includes('@clerk/clerk-js@6.50.1')) {
    return append.apply(this, elements);
  }
  window.Clerk = {
    load: async () => {},
    session: location.search.includes('signed_out') ? null : { getToken: async () => 'fixture-clerk-jwt' },
    mountSignIn: (container) => {
      const button = document.createElement('button');
      button.className = 'button primary';
      button.textContent = 'Continue with Google';
      container.append(button);
    },
  };
  element.onload();
};
"""

snapshot = {
    "email": "hum-fixture@example.invalid",
    "plan": "pro",
    "interval": "month",
    "notice": None,
    "hasBilling": True,
    "usage": {"usedSeconds": 7200, "limitSeconds": 54000, "resetsAt": 1796760000000},
    "devices": [{"id": "test-mac", "name": "Design Mac"}],
}


def main():
    output.mkdir(parents=True, exist_ok=True)
    handler = functools.partial(SimpleHTTPRequestHandler, directory=root / "site")
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server, sync_playwright() as playwright:
        host = f"http://127.0.0.1:{server.server_port}"
        Thread(target=server.serve_forever, daemon=True).start()
        chrome_path = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        browser = playwright.chromium.launch(executable_path=chrome_path, headless=True)
        for theme, width in [("light", 1440), ("dark", 1440), ("light", 375), ("dark", 375)]:
            context = browser.new_context(color_scheme=theme, viewport={"width": width, "height": 900})
            page = context.new_page()
            page.add_init_script(clerk_fixture)
            page.route("**/account/dev-config.json", lambda route: route.fulfill(json={
                "backendUrl": backend,
                "clerkPublishableKey": "pk_test_fixture",
            }))
            errors = []
            link_requests = []
            page.on("pageerror", lambda error: errors.append(str(error)))

            def handle(route):
                url = route.request.url
                headers = {"Access-Control-Allow-Origin": host}
                if route.request.method == "OPTIONS":
                    headers.update({
                        "Access-Control-Allow-Headers": "authorization, content-type",
                        "Access-Control-Allow-Methods": "GET, POST, DELETE",
                    })
                    route.fulfill(status=204, headers=headers)
                elif url.endswith("/web/account"):
                    route.fulfill(json=snapshot, headers=headers)
                elif url.endswith("/web/account/delete"):
                    assert route.request.post_data_json == {"confirm": True}
                    route.fulfill(status=204, headers=headers)
                elif url.endswith("/web/devices/link"):
                    link_requests.append(url)
                    assert route.request.post_data_json["challenge"] == "a" * 43
                    route.fulfill(json={"code": "b" * 43}, headers=headers)
                elif url == host + "/account/connect.js":
                    source = (root / "site" / "account" / "connect.js").read_text()
                    # Check the emitted URL without launching the installed app.
                    route.fulfill(content_type="text/javascript", body=source.replace(
                        "location.replace(url);", "window.testCallback = url;"))
                elif url.startswith(host + "/"):
                    route.fallback()
                else:
                    route.abort()

            page.route("**/*", handle)
            page.goto(host + "/account/")
            expect(page.get_by_text("Hum Pro monthly")).to_be_visible()
            expect(page.get_by_text("2 of 15 hr")).to_be_visible()
            expect(page.get_by_role("button", name="Manage subscription")).to_be_visible()
            expect(page.get_by_role("button", name="Sign out Design Mac")).to_be_visible()
            page.screenshot(path=output / f"account-{width}-{theme}.png")
            page.get_by_role("button", name="Delete account").click()
            expect(page.get_by_role("dialog")).to_be_visible()
            expect(page.get_by_role("button", name="Keep account")).to_be_focused()
            page.keyboard.press("Escape")
            expect(page.get_by_role("dialog")).not_to_be_visible()
            expect(page.get_by_role("button", name="Delete account")).to_be_focused()
            page.get_by_role("button", name="Delete account").click()
            page.get_by_role("dialog").get_by_role("button", name="Delete account").click()
            expect(page.get_by_role("status")).to_have_text("Your account was deleted.")

            start = host + "/account/connect/?state=state-fixture-123456&device=Design%20Mac&challenge=" + "a" * 43
            page.goto(start + "&signed_out=1")
            expect(page.get_by_role("button", name="Continue with Google")).to_be_visible()
            expect(page.get_by_role("link", name="Cancel")).to_have_attribute(
                "href", "speaktype://connected?error=cancelled&state=state-fixture-123456")
            page.screenshot(path=output / f"connect-{width}-{theme}.png")
            page.goto(start, wait_until="commit")
            expect(page.get_by_text("Connect Hum on Design Mac.")).to_be_visible()
            connect = page.get_by_role("button", name="Connect this Mac")
            expect(connect).to_be_visible()
            assert not link_requests
            page.screenshot(path=output / f"confirm-{width}-{theme}.png")
            connect.click()
            expect(page.get_by_role("link", name="Open Hum")).to_have_attribute(
                "href", "speaktype://connected?code=" + "b" * 43 + "&state=state-fixture-123456")
            assert len(link_requests) == 1
            page.goto(start + "&scheme=ftp&signed_out=1")
            expect(page.get_by_role("link", name="Cancel")).to_have_attribute(
                "href", "speaktype://connected?error=cancelled&state=state-fixture-123456")
            iphone = start.replace("Design%20Mac", "Test%20iPhone") + "&scheme=hum"
            page.goto(iphone + "&signed_out=1")
            expect(page.get_by_role("link", name="Cancel")).to_have_attribute(
                "href", "hum://connected?error=cancelled&state=state-fixture-123456")
            page.goto(iphone)
            page.get_by_role("button", name="Connect this iPhone").click()
            expect(page.get_by_role("link", name="Open Hum")).to_have_attribute(
                "href", "hum://connected?code=" + "b" * 43 + "&state=state-fixture-123456")
            assert page.evaluate("window.testCallback") == "hum://connected?code=" + "b" * 43 + "&state=state-fixture-123456"
            assert len(link_requests) == 2
            page.goto(host + "/account/connect/")
            expect(page.get_by_role("alert")).to_have_text("Start sign-in again from Hum on your Mac.")
            assert not errors, errors
            context.close()
        browser.close()
        server.shutdown()
    print("Account and Mac sign-in browser fixtures passed.")


if __name__ == "__main__":
    main()
