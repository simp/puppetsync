# Manage ONLY GitHub Action-related files in Puppet modules
#
# For pupmods whose other baseline files belong to someone else, like a fork
# of a Vox Pupuli module that keeps upstream's modulesync-managed Gemfile,
# Rakefile, spec_helper and lint configs.  Assign it per repo in Hiera:
#
#     # data/repos/<repo_name>.yaml
#     classes:
#       - 'role::pupmod_github_actions_only'
class role::pupmod_github_actions_only {
  include 'profile::pupmod::base'
  include 'profile::github_actions'
}
