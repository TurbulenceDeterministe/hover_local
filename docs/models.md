# Models and endpoints

[Hover](../README.md) · [Benchmarks](development.md#benchmark) · [Speech options](speech.md)

Hover uses Holo 4 27B from the [H Models API](https://platform.hcompany.ai/settings/api-keys), on its own endpoint
(`holo4-27b-hover`). The shared `holo4-27b`, then `holo4-35b-a3b`, take over at the rate limit and when an answer is slow to start.

## Your own server

Hover can call any OpenAI-compatible server. During setup, choose **Use a local model**. In Settings, open **Vault**
and choose **Connect** under **Local model**. Enter:

- the server's base URL, usually ending in `/v1` (a pasted `/chat/completions` URL is also accepted);
- the model identifier shown by the server;
- its API key, if it requires one. The key is optional and is stored in Hover's encrypted Vault.

Hover adds `/chat/completions` to the base URL. Your H key is only sent to H, and the local key is only sent to your
server. Changes apply without a command or a relaunch. Choose **Remove** to disconnect the local model.

For vLLM, start it with `--enable-auto-tool-choice --tool-call-parser qwen3_coder`. The equivalent Terminal
configuration is:

```bash
defaults write io.holodive.agent baseURL http://127.0.0.1:8000/v1
defaults write io.holodive.agent model my-model
```

Set `HOLO_BASE_KEY` in `.env.holo` if the server asks for a key.

Hover then uses that one model, with no per-minute limit and no race between models. If an H account is also
connected and the server cannot be reached or answers 404 or 5xx, calls go to the H Models API with
`holo4-27b-hover` (`hFallbackModel`) for a minute. The task log then has a `fellBack` event. Without an H account,
Hover reports the local connection error instead and sends nothing to H.

To restore the defaults from Terminal:

```bash
defaults delete io.holodive.agent baseURL
defaults delete io.holodive.agent model
```

## Several vision endpoints

The **Image recognition endpoints** card in Settings › Vault saves any number of OpenAI-compatible vision profiles.
Each has a name, base URL, model identifier and optional API key stored separately in the Vault. Select the active
profile with its radio button, or **Same as chat model** to restore the default routing.

Only requests containing an image use the active vision profile; text-only requests stay on the chat model. An
explicit vision profile serves one model, without a chat-model race or fallback to H. During setup, open **Image
recognition endpoints** on the model page to manage the same profiles.

See the [benchmark guide](development.md#benchmark) and the [model evaluation suite](../bench/models/README.md)
to compare models.
