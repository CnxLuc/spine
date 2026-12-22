// Tells iPhones and iPads that Spine's app opens this server's links, so a tap
// in Messages goes straight to the app where it's installed, and to the page
// where it isn't. iOS reads this file when it installs the app.
//
// appId is the app's identifier after its team's: ABCDE12345.com.example.spine.
// Without one, the server has no app, and its links open in the browser.
const APP_ID = /^[A-Z0-9]{10}\.[A-Za-z0-9.-]+$/;

export function appLinks(appId) {
  if (!APP_ID.test(appId ?? '')) return new Response('Not found', { status: 404 });
  return Response.json(
    { applinks: { details: [{ appIDs: [appId], components: [{ '/': '/????????', comment: 'A shared article' }] }] } },
    { headers: { 'cache-control': 'public, max-age=3600' } },
  );
}
