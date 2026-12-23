# Speech recognition

[Hover](../README.md) · [User guide](usage.md) · [Build from source](development.md)

## Choose a speech engine

Select **Speech** in the Hover or Dock menu to change the transcription engine.

| Engine | Where audio goes | Setup |
| --- | --- | --- |
| ElevenLabs Scribe | ElevenLabs | The default once connected. Choose **Connect ElevenLabs** in setup or in **Vault**. |
| Gradium | Gradium | Choose **Connect Gradium** in **Vault** and paste a Studio key. Used when ElevenLabs is not connected, or when selected under **Speech**. |
| Parakeet | Stays on this Mac | Choose **On this Mac** and download the model (483 MB). No account or key. |
| Whisper large-v3 | Your GPU endpoint | [Set the server address](#gpu-whisper). |

Without a cloud connection or a custom endpoint, Parakeet transcribes on the Mac once it is downloaded.
Hover no longer uses Apple’s speech recognition.
The selected Holo model still receives the request text and relevant screen information.
The Vault's **Check** reports the region for Gradium. By default Gradium takes the nearest one, in Europe or in the
United States; [keeping audio in Europe](https://docs.gradium.ai/guides/data-residency.md) is an option of its paid plans.

## Languages

There is no language to set. Each sentence is recognised in the language you say it in, and Hover answers in that
language. **Hover → Spoken Input** can hold it to one language, if yours is often taken for another.

| | ElevenLabs Scribe | Gradium | Parakeet (this Mac) |
| --- | --- | --- | --- |
| English, French, German, Spanish, Italian, Portuguese, Dutch, Polish, Swedish, Finnish | Yes | Yes | Yes |
| Norwegian, Japanese, Korean, Arabic, Hindi | Yes | Yes | No |
| Language told by itself | Yes | Yes (`any`) | Yes |

Sources: [Gradium](https://docs.gradium.ai/guides/languages.md),
[Parakeet](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) (it knows 25 European languages; Hover keeps to these ten, so a
short word is not heard as Russian or Greek), [Scribe](https://elevenlabs.io/docs/overview/capabilities/speech-to-text)
(over 90 languages).

“Stop”, “arrête”, “stopp”, “止めて” and their like stop Hover at once in all 15. What Hover says by itself during a task
(“Waiting for you”, why it stopped) is in English or French; menus and settings are in English.

## Connect a speech account

Setup offers the model on this Mac, or ElevenLabs with your own account or key. To change it later or use Gradium,
open **Hover → Settings… → Vault**.

- **Connect ElevenLabs** opens the browser using the bundled [ElevenLabs CLI](https://elevenlabs.io/docs/eleven-agents/operate/cli).
  Review the permissions before approving. The CLI asks for access beyond transcription.
  If you prefer a restricted speech-to-text key, choose **Advanced** and paste it instead.
  Hover checks Scribe access before saving the connection. **Disconnect** removes this
  app’s local session. It leaves other ElevenLabs logins alone.
- **Connect Gradium** opens [Gradium Studio](https://studio.gradium.ai/). Create a personal API key,
  return to the Vault, paste it and choose **Save**. If you already have a key, choose **Advanced**
  to skip the browser. Hover checks the connection without sending microphone audio.
- **Replace** checks a new speech key before replacing the saved one.
  **Remove** deletes the local key. To revoke the key, use the provider’s dashboard.

The selected speech service receives your audio during dictation and may charge your account.
Choose **Speech → On this Mac** to use local dictation.

## On this Mac

[Parakeet TDT 0.6b v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) (NVIDIA, CC BY 4.0) turns your
voice into text on your Mac, in [ten languages](#languages). It shows the words while you speak and works without internet.
The Holo model still needs a connection.

Choose **Download** in setup or in **Hover → Settings… → Vault**. Hover downloads
[FluidInference’s Core ML version](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml) from Hugging Face
to `~/.cache/parakeet`, checks every file, then macOS prepares it once, which can take a minute.
**Remove** in the Vault deletes it.

Parakeet works best on sentences. It can mishear a single word such as “up”, more often in French.

## Hands-free checks

On hosted H, a model checks whether a sentence was directed at Hover.
The app can prepare a response while it waits. A failed check drops that turn.
For a minute after Hover asks you something, the check also gets that question, so a short answer such as a name counts.
Sentences begun in the first 30 seconds after you open the microphone skip it: you have just turned to Hover.
Push-to-talk, explicit wake word mode and self-hosted models skip this extra call.
Stop remains immediate. If the connection to the speech service was lost, Hover connects again and sends the recording of
what you just said; it reports an error only when that fails too. Speech hints use built-in terms and vocabulary you supply.

## GPU Whisper and other STT endpoints

Open **Settings › Vault › Speech-to-text endpoints** and choose **Add** to save an OpenAI-compatible transcription
server. Each profile has a name, base URL, model identifier and optional API key stored separately in the Vault.
Save several profiles, then select the active one with its radio button or in the **Speech** menu. A pasted
`/audio/transcriptions` URL is normalized to its base URL. The same card is available during setup.

The former single-server commands still work and migrate into a profile on the next save:

```bash
defaults write io.holodive.agent whisperURL http://127.0.0.1:18004/v1
defaults write io.holodive.agent speechEngine whisper-gpu
```

Whisper receives the audio and returns the final words for utterances up to 30 seconds.
Parakeet, when downloaded, displays interim words and gives the final ones if the server does not answer.
Use `defaults delete io.holodive.agent speechEngine` to restore automatic selection.

## Experimental speech detection

Both models run locally and are off by default. Enable either independently and restart Hover.
Each installer converts published weights to Core ML, checks the output and installs the model under
`~/.cache`. If the model is missing or fails to load, the usual speech filter and timing still work.
Transcription follows the speech engine selected above.

[Silero VAD](https://github.com/snakers4/silero-vad) (MIT) can filter out music and other sustained
sounds. It checks every 32 ms, with a threshold of 0.6 for speech and 0.45 for continuing speech.
Hover still checks loudness and onset time.

```sh
uv run scripts/silero-vad.py
defaults write io.holodive.agent sileroVAD -bool YES
```

[Smart Turn v3.2](https://github.com/pipecat-ai/smart-turn) (BSD 2-Clause) uses intonation and pace
to tell finished requests from unfinished ones without Scribe. The usual 550 ms pause becomes 1.1 s
when the request sounds unfinished and 350 ms when it sounds finished, unless its last words call for
more ("and", "the", "uh"). Requests under 0.7 s keep their original timing. Check `smartTurn` in the
task log to review predictions.

```sh
uv run scripts/smart-turn.py
defaults write io.holodive.agent smartTurn -bool YES
```

To disable either option, repeat its `defaults write` command with `NO` and restart the app.

The end of a spoken turn is soft, with or without these models. Holo starts on the request at once,
but its first action waits `turnSettleMs` (400 ms, less than Holo's usual time to a first action). If
you speak again before that, the call is dropped and the next words join the request; a cough or a
click puts the request back as it was. On 80 human clips of the Smart Turn test set replayed through
`hover-bench --ears`, this cuts requests split in two from 15 to 5 without the models, and with
Silero and Smart Turn ends finished requests about 0.17 s sooner (median) with 7 split against 15.
