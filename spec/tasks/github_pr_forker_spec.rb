require 'spec_helper'
require 'ostruct'

# The plain rspec run doesn't install octokit (it lives in .gems/, for Bolt's
# Ruby). GitHubPRForker only needs Octokit::Client and Octokit::NotFound, and
# every client call here is stubbed, so stand in for the gem when it's absent.
begin
  require 'octokit'
rescue LoadError
  module Octokit
    class Error < StandardError; end
    class NotFound < Error; end

    class Client
      def initialize(*); end
    end
  end
  $LOADED_FEATURES << 'octokit.rb'
end

require File.join(REPO_ROOT, 'dist', 'puppetsync', 'files', 'github_pr_forker')

describe GitHubPRForker do
  subject(:forker) { described_class.new('token') }

  let(:client) { double('Octokit::Client') }

  def repo(full_name, fork: false, source: nil)
    owner, name = full_name.split('/')
    OpenStruct.new(full_name: full_name, name: name, owner: OpenStruct.new(login: owner),
                   fork: fork, source: source)
  end

  def as_fork_entry(r)
    # forks() entries are indexed like hashes
    { owner: { login: r.owner.login }, full_name: r.full_name }
  end

  # The network root, and SIMP's fork of it (default branch simp-master)
  let(:root) { repo('voxpupuli/puppet-selinux') }
  let(:simp_fork) { repo('simp/pupmod-voxpupuli-selinux', fork: true, source: root) }

  before(:each) do
    allow(Octokit::Client).to receive(:new).and_return(client)
    allow(client).to receive(:repo).with('simp/pupmod-voxpupuli-selinux').and_return(simp_fork)
    allow(client).to receive(:repo).with('silug/pupmod-voxpupuli-selinux').and_raise(Octokit::NotFound)
  end

  describe '#user_fork_of_repo' do
    it 'returns a direct fork of the upstream repo' do
      direct = repo('silug/pupmod-voxpupuli-selinux', fork: true, source: root)
      allow(client).to receive(:forks).and_return([as_fork_entry(repo('someone/x')), as_fork_entry(direct)])

      expect(forker.user_fork_of_repo('simp/pupmod-voxpupuli-selinux', 'silug')[:full_name])
        .to eq('silug/pupmod-voxpupuli-selinux')
    end

    it "finds the user's sibling fork in the upstream's fork network (simp/puppetsync#83)" do
      sibling = repo('silug/puppet-selinux', fork: true, source: root)
      allow(client).to receive(:forks).and_return([])
      allow(client).to receive(:repo).with('silug/puppet-selinux').and_return(sibling)

      expect(forker.user_fork_of_repo('simp/pupmod-voxpupuli-selinux', 'silug')).to eq(sibling)
    end

    it 'ignores a same-named repo from a different fork network' do
      stranger = repo('silug/puppet-selinux', fork: true, source: repo('someone-else/puppet-selinux'))
      allow(client).to receive(:forks).and_return([])
      allow(client).to receive(:repo).with('silug/puppet-selinux').and_return(stranger)

      expect(forker.user_fork_of_repo('simp/pupmod-voxpupuli-selinux', 'silug')).to be_nil
    end

    it 'ignores a same-named repo that is not a fork' do
      allow(client).to receive(:forks).and_return([])
      allow(client).to receive(:repo).with('silug/puppet-selinux').and_return(repo('silug/puppet-selinux'))

      expect(forker.user_fork_of_repo('simp/pupmod-voxpupuli-selinux', 'silug')).to be_nil
    end

    it 'returns nil when the user has no fork anywhere in the network' do
      allow(client).to receive(:forks).and_return([])
      allow(client).to receive(:repo).with('silug/puppet-selinux').and_raise(Octokit::NotFound)

      expect(forker.user_fork_of_repo('simp/pupmod-voxpupuli-selinux', 'silug')).to be_nil
    end

    it 'looks for a same-named fork of a repo that is not itself a fork' do
      aide = repo('simp/pupmod-simp-aide')
      allow(client).to receive(:repo).with('simp/pupmod-simp-aide').and_return(aide)
      allow(client).to receive(:forks).and_return([])
      allow(client).to receive(:repo).with('silug/pupmod-simp-aide').and_raise(Octokit::NotFound)

      expect(forker.user_fork_of_repo('simp/pupmod-simp-aide', 'silug')).to be_nil
    end
  end

  describe '#existing_pr' do
    let(:sibling) { repo('silug/puppet-selinux', fork: true, source: root) }

    def pr(login, head_repo, head_ref, base_ref)
      OpenStruct.new(user: OpenStruct.new(login: login), head: OpenStruct.new(repo: head_repo, ref: head_ref),
                     base: OpenStruct.new(ref: base_ref))
    end

    before(:each) { allow(client).to receive(:forks).and_return([]) }

    it 'returns nil without comparing heads when the user has no fork' do
      allow(client).to receive(:repo).with('silug/puppet-selinux').and_raise(Octokit::NotFound)
      allow(client).to receive(:pull_requests).and_return([pr('silug', sibling, 'feature', 'simp-master')])

      expect(forker.existing_pr('simp/pupmod-voxpupuli-selinux', 'simp-master', 'silug', 'feature')).to be_nil
    end

    it "finds the PR from the user's sibling fork, skipping PRs whose head repo is gone" do
      allow(client).to receive(:repo).with('silug/puppet-selinux').and_return(sibling)
      wanted = pr('silug', sibling, 'feature', 'simp-master')
      allow(client).to receive(:pull_requests).and_return([pr('silug', nil, 'feature', 'simp-master'), wanted])

      expect(forker.existing_pr('simp/pupmod-voxpupuli-selinux', 'simp-master', 'silug', 'feature')).to eq(wanted)
    end
  end
end
