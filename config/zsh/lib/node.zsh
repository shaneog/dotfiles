#!/usr/bin/env zsh

# The base layer may manage Node through nvm, wrapping node/npm/nvm in shell
# functions. Its npm wrapper is what points npm at a private registry, and its
# cache location is its own business, so hand Node over wholesale rather than
# reaching into it. Runtimes are otherwise mise's job now; see mise.zsh.
if (( $+functions[nvm] + $+functions[node] + $+functions[npm] )); then
  return
fi

# Keep npm's cache out of the home directory.
export NPM_CONFIG_CACHE="$XDG_DATA_HOME/npm"

# Leave a release alone for its first week. Most poisoned packages are found
# and withdrawn within days, and nothing here needs a version on the day it is
# published. npm counts in days and pnpm in minutes. A version of either from
# before it had the setting ignores the variable without a word.
#
# Below the guard above on purpose: a base layer's registry may not say when a
# version was published, and its npm is not ours to slow down.
#
# When the week is in the way, for one command: `npm install --min-release-age=0`
# or `pnpm add --config.minimumReleaseAge=0`.
export NPM_CONFIG_MIN_RELEASE_AGE=7
export PNPM_CONFIG_MINIMUM_RELEASE_AGE=10080
