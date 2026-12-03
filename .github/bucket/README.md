# funes integrations

The agent integrations Hugging Face maintains for [funes](https://github.com/huggingface/funes),
and the catalog `funes add <id>` installs them from.

<img class="block dark:hidden" alt="The maintained integrations, with the id and newest release of each" src="https://huggingface.co/buckets/huggingface/funes-integrations/resolve/badge-light.svg">
<img class="hidden dark:block" alt="The maintained integrations, with the id and newest release of each" src="https://huggingface.co/buckets/huggingface/funes-integrations/resolve/badge-dark.svg">

To add one to your agent, [install funes](https://github.com/huggingface/funes#get-funes), then run
`funes add` with its id.

`catalog.json` lists every release, and each release redraws the badge above from it. A release is
under `<id>/<version>/`: the integration packed as `<id>.tar.gz`, with its `SHA256SUMS` beside it.
A published version is never replaced.

[Source and documentation](https://github.com/huggingface/funes-integrations) ·
[funes](https://github.com/huggingface/funes)
