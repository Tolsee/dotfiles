# Devin plugin

The shared skills packaged as a plugin for Devin for Terminal and the hosted Devin agent
(same format: [CLI plugins](https://docs.devin.ai/cli/extensibility/plugins/overview.md),
[hosted plugins](https://docs.devin.ai/product-guides/plugins.md)).

Contents: `babysit-pr` and `writing-release-posts`. Rules and MCP servers are left out on purpose: `AGENTS.md` carries
personal Herdr and work-setup specifics, and MCP servers are installed in Devin separately.

## Install

CLI, once `devin auth login` is done:

```bash
./ai/devin-plugin/install        # syncs the skills, then devin plugins install --local (asks to trust)
./ai/devin-plugin/install -y     # skip the trust prompt (what ./setup does)
devin plugins info tulsi-skills  # check it
```

From any machine, straight from GitHub: `devin plugins install <owner>/<repo>#ai/devin-plugin`.

Hosted Devin: Customize, pick a scope, Plugins, Add plugin, From repository, then the repo
URL and the path `ai/devin-plugin`. This step has no script.

## Change the skills

Edit the skill under `ai/skills/`, then run `./ai/devin-plugin/sync`. The plugin holds real
copies (a `#subdir` install does not carry symlinks to `../skills`), and `./test devin` fails
when a copy drifts. To add a skill, put its name in `SKILLS` in `sync`, bump `version` in
`.devin-plugin/plugin.json`, and sync.

Plain skills already reach Devin for Terminal through `./ai/skills/install` (`~/.agents/skills`);
the plugin is for sharing and for hosted Devin.
