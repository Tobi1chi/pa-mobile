# Working on pa-mobile

pa-mobile is the Flutter phone client (iOS + Android) for DSH-OpenPA. Read the [DSH-OpenPA architecture](https://github.com/Tobi1chi/DSH-OpenPA/blob/main/docs/architecture.md) and the [pa-imgateway module note](https://github.com/Tobi1chi/DSH-OpenPA/blob/main/docs/modules/pa-imgateway.md) first.

## Boundaries

- The app is a channel, not a second agent. Talk to the main PA (`pa-main`) through the host-side adapter `pa-imgateway-app`; do not call models from the phone.
- Pairing, routing, retries and approvals belong to the gateway. The app renders them and returns the user's answer.
- Keep the visual language of pa-ui (`--pa-*` tokens in `pa-ui/src/client/pa.css`): warm paper background, indigo accent `#4655D4`, amber "等你" state, the agent name and avatar chosen by the user.
- Subtitles show state, time or source only. Action labels are short verbs.

## Human-only steps

- The human installs Tailscale, scans pairing QR codes, signs builds and grants OS permissions (notifications, microphone, camera, battery optimisation).
- Never commit device tokens, tailnet hostnames, signing material or real chat content. Use synthetic data in designs and tests.
