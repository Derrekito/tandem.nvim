// Asks before every shell command, so the live test gets a question on demand.
export default function (pi: any) {
  pi.on("tool_call", async (event: any, ctx: any) => {
    if (event.toolName !== "bash") return;
    const ok = await ctx.ui.confirm("Run command?", event.input.command);
    if (!ok) return { block: true, reason: "The user said no." };
  });
}
