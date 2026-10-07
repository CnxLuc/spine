// The bridge between the reader and the app around it. The reader posts what
// happens (a lens changed, a note arrived, a link was tapped); the app answers
// requests and streams ChatGPT's replies back through spineNative.deliver.
// Sign-ins and tokens stay in the app: the reader only ever sees text.

const handlers = () => window.webkit?.messageHandlers ?? {};

export function post(type, detail = {}) {
  try {
    handlers().spine?.postMessage({ type, ...detail });
  } catch (error) {
    console.warn('Spine bridge', type, error);
  }
}

// A question the app answers, like the saved notes for this article.
export async function request(type, detail = {}) {
  const reply = handlers().spineReply;
  if (!reply) return null;
  try {
    return await reply.postMessage({ type, ...detail });
  } catch (error) {
    console.warn('Spine bridge', type, error);
    return null;
  }
}

const streams = new Map();
let serial = 0;

// The app calls this with each piece of a streamed reply.
window.spineNative = {
  deliver(id, message) {
    streams.get(Number(id))?.(message);
  },
};

// One read: the reply streams through onText and resolves with the parsed
// JSON. Aborting the signal stops the request in the app too.
export function ask(kind, user, onText, signal) {
  return new Promise((resolve, reject) => {
    const id = ++serial;
    let text = '';
    let settled = false;
    const finish = () => {
      settled = true;
      streams.delete(id);
      signal?.removeEventListener('abort', abort);
    };
    const abort = () => {
      if (settled) return;
      finish();
      post('cancel', { id });
      reject(Object.assign(new Error('Stopped.'), { code: 'aborted' }));
    };
    if (signal?.aborted) {
      reject(Object.assign(new Error('Stopped.'), { code: 'aborted' }));
      return;
    }
    signal?.addEventListener('abort', abort);
    streams.set(id, message => {
      if (settled) return;
      if (message.type === 'delta') {
        text += message.text;
        onText?.(text);
      } else if (message.type === 'done') {
        finish();
        try {
          resolve({ json: JSON.parse(message.text || text), model: message.model, usage: message.usage });
        } catch {
          reject(Object.assign(new Error('The notes came back incomplete. Try again.'), { code: 'parse' }));
        }
      } else if (message.type === 'error') {
        finish();
        reject(Object.assign(new Error(message.message), { code: message.code }));
      }
    });
    post('ask', { id, kind, user });
  });
}
