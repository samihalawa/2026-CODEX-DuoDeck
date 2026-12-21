# DuoDeck Midscene Connect Device

Connect any Mac running **DuoDeck Host** to **Midscene.js** (`@midscene/connect` 1.20.1+) using DuoDeck's public Streamable HTTP MCP endpoint. Because DuoDeck Host already holds Screen Recording and Accessibility permissions (and works on the lock screen when enabled), Midscene can drive dialogs, System Settings, and password prompts that standard automation tools miss.

## Run with Midscene Connect

```bash
export DUODECK_MCP_URL="https://duodeck.megawebs.com/mcp/<token>"
npx -y @midscene/connect@1.20.1 serve packages/midscene-duodeck/duodeck.device.mjs
```

Open `http://127.0.0.1:5820/info` to inspect the exposed actions (`tap`, `doubleClick`, `rightClick`, `move`, `swipe`, `scroll`, `typeText`, `keyboardPress`).

## Model configuration (example with local Gemma or OpenRouter)

```bash
# Local Gemma (litert-lm serve --host 127.0.0.1 --port 9379)
export OPENAI_BASE_URL="http://127.0.0.1:9379/v1"
export OPENAI_API_KEY="local"
export MIDSCENE_MODEL_NAME="gemma-4-e2b-it"

# Or OpenRouter
export OPENAI_BASE_URL="https://openrouter.ai/api/v1"
export OPENAI_API_KEY="sk-or-..."
export MIDSCENE_MODEL_NAME="google/gemini-2.5-flash"
```

## Drive from the Midscene SDK

```js
import { agentOverConnectProtocol } from '@midscene/connect';

const agent = await agentOverConnectProtocol({ url: 'http://127.0.0.1:5820' });
const app = await agent.aiQuery('What app is currently frontmost?');
console.log(app);
```
