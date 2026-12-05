# Using the gateway (for friends)

- **Base URL:** `https://litellm.<public zone>/v1` (the operator sends you the full address). Always `https`.
- **API key:** the `sk-…` key the operator gave you. It is yours alone; ask for a new one if it leaks.
- **API:** OpenAI-compatible. `POST /v1/chat/completions`, `POST /v1/completions` and `GET /v1/models` work; nothing else does.

| Model name | What happens to your prompt on the server |
|---|---|
| `Qwen4-35B-A3B-oQ8e-mtp` | Not stored in the server's prompt cache. Use this unless you have a reason not to. |
| `Qwen4-35B-A3B-oQ8e-mtp:cache` | Stored in the prompt cache, memory and disk. Long conversations and repeated long prompts answer faster. |

- **Set `stream: true`.** A reply that sends nothing for 100 seconds is cut off with error 524.
- **Limits:** 30 requests per minute and 2 at a time per key, 4 at a time for everyone together. Over the limit you get error 429; wait and retry.
- The operator sees how many tokens each key uses, never the text. Requests pass through Cloudflare, which can read them in transit.
- This is one machine in a house. It will sometimes be busy, restarting or off.
