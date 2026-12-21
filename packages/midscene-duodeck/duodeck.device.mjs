/**
 * Midscene Connect (@midscene/connect 1.20.1) device adapter for DuoDeck Host MCP.
 *
 * Bridges Midscene's SDK, CLI, and Playground to any Mac running DuoDeck Host
 * over its public Streamable HTTP MCP endpoint — including system dialogs,
 * password prompts, System Settings, and the lock screen.
 *
 * Usage:
 *   DUODECK_MCP_URL="https://duodeck.megawebs.com/mcp/<token>" \
 *     npx @midscene/connect serve packages/midscene-duodeck/duodeck.device.mjs
 */

async function callMcpTool(mcpUrl, token, name, args = {}) {
  const headers = {
    'Content-Type': 'application/json',
    Accept: 'application/json, text/event-stream',
  };
  if (token) headers.Authorization = `Bearer ${token}`;

  const res = await fetch(mcpUrl, {
    method: 'POST',
    headers,
    body: JSON.stringify({
      jsonrpc: '2.0',
      id: Date.now(),
      method: 'tools/call',
      params: { name, arguments: args },
    }),
  });
  if (!res.ok) {
    throw new Error(`DuoDeck MCP HTTP ${res.status}: ${await res.text()}`);
  }
  const payload = await res.json();
  if (payload.error) {
    throw new Error(`DuoDeck MCP error ${payload.error.code}: ${payload.error.message}`);
  }
  const result = payload.result || {};
  if (result.isError) {
    const errText = (result.content || []).find((c) => c.type === 'text')?.text || 'Tool failed';
    throw new Error(errText);
  }
  return result.content || [];
}

function parseScreenshotSize(content) {
  const text = content.find((c) => c.type === 'text')?.text || '';
  const m = /(\d+)x(\d+)/.exec(text);
  return m ? { width: Number(m[1]), height: Number(m[2]) } : null;
}

export default {
  name: 'DuoDeck Mac',
  description: 'Remote macOS desktop controlled through DuoDeck Host MCP (works on dialogs, System Settings, and lock screen).',
  pointerType: 'mouse',
  options: {
    type: 'object',
    properties: {
      url: {
        type: 'string',
        description: 'DuoDeck MCP URL (e.g. https://duodeck.megawebs.com/mcp/<token>). Defaults to DUODECK_MCP_URL.',
      },
      token: {
        type: 'string',
        description: 'Optional Bearer token if using the bare /mcp endpoint. Defaults to DUODECK_MCP_TOKEN.',
      },
    },
  },
  async connect(options = {}) {
    const mcpUrl = options.url || process.env.DUODECK_MCP_URL;
    const token = options.token || process.env.DUODECK_MCP_TOKEN || '';
    if (!mcpUrl) {
      throw new Error('Set DUODECK_MCP_URL or pass --option url=https://duodeck.megawebs.com/mcp/<token>');
    }
    let lastSize = { width: 1568, height: 1014 };

    return {
      async screenshot() {
        const content = await callMcpTool(mcpUrl, token, 'screenshot');
        const img = content.find((c) => c.type === 'image' && c.data);
        if (!img) throw new Error('DuoDeck screenshot returned no image');
        const parsed = parseScreenshotSize(content);
        if (parsed) lastSize = parsed;
        return `data:${img.mimeType || 'image/jpeg'};base64,${img.data}`;
      },

      async size() {
        return lastSize;
      },

      actions: {
        async tap(x, y) {
          await callMcpTool(mcpUrl, token, 'click', { x, y, button: 'left', count: 1 });
        },
        async doubleClick(x, y) {
          await callMcpTool(mcpUrl, token, 'double_click', { x, y });
        },
        async rightClick(x, y) {
          await callMcpTool(mcpUrl, token, 'right_click', { x, y });
        },
        async move(x, y) {
          await callMcpTool(mcpUrl, token, 'move', { x, y });
        },
        async swipe(fromX, fromY, toX, toY) {
          await callMcpTool(mcpUrl, token, 'drag', { from_x: fromX, from_y: fromY, to_x: toX, to_y: toY });
        },
        async scroll(dx, dy, x, y) {
          await callMcpTool(mcpUrl, token, 'scroll', {
            dx: Number(dx || 0),
            dy: Number(dy || 0),
            ...(typeof x === 'number' && typeof y === 'number' ? { x, y } : {}),
          });
        },
        async typeText(text) {
          await callMcpTool(mcpUrl, token, 'type_text', { text: String(text ?? '') });
        },
        async keyboardPress(keys) {
          await callMcpTool(mcpUrl, token, 'press_keys', { keys: String(keys ?? '') });
        },
      },
    };
  },
};
