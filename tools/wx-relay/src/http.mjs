// fetch with retries. Servers close idle kept-alive connections, and a
// request sent on one just as it closes fails ("other side closed"); busy
// servers answer 502, 503 or 504 now and then. Both are worth retrying.

const RETRY_STATUS = new Set([502, 503, 504]);

/** A fetch that tries again, up to tries times in all, after a dropped connection or a 502/503/504. */
export function retrying(fetchImpl = fetch, { tries = 3, delayMs = 500 } = {}) {
  return async (url, options) => {
    for (let attempt = 1; ; attempt++) {
      let res;
      try {
        res = await fetchImpl(url, options);
      } catch (e) {
        if (attempt >= tries || e.name === 'AbortError') throw e;
        await new Promise((r) => setTimeout(r, delayMs * attempt));
        continue;
      }
      if (!RETRY_STATUS.has(res.status) || attempt >= tries) return res;
      await res.arrayBuffer().catch(() => {}); // release the connection
      await new Promise((r) => setTimeout(r, delayMs * attempt));
    }
  };
}

/** The default fetch of this tool. */
export const fetchWithRetry = retrying();
