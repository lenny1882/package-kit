// TODO: what this mod is for, and why it exists. The starter below refuses one
// Bash command, to show the shape of a guard; replace it.
//
// The API: the plugin-authoring skill, and the types it names.
import type { Register } from 'claude-code'

export const register: Register = on => {
  on('tool.call', { tool: 'Bash' }, ($, e, next) =>
    /^\s*rm\s+-rf\s+\/\s*$/.test(e.command)
      ? { deny: `${$.plugin.name}: refusing rm -rf /` }
      : next(e),
  ).catch(($, e, next) =>
    next.called ? next(e) : { deny: `${$.plugin.name}: its guard failed.` },
  )
}
