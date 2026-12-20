// Loaded into pi by backends/pi.lua: connects this session to nvim's tools.
// The address comes through the environment, since arguments are visible to
// every user of the machine.
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

export default function (pi: ExtensionAPI) {
  const { TANDEM_TOOLS_URL: url, TANDEM_TOOLS_TOKEN: token } = process.env;
  if (!url || !token) return;
  pi.registerMcpServer("tandem", {
    url,
    headers: { Authorization: `Bearer ${token}` },
    description: "Read and edit buffers, and open files, in the user's Neovim",
    // A few tools, used in nearly every run: showing them outright is cheaper than
    // having the model look them up through codemode.
    exposure: "direct",
  });
}
