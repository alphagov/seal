require "spec_helper"
require_relative "../lib/github_fetcher"

RSpec.describe GithubFetcher do
  let(:team) do
    Team.new(
      use_labels:,
      security_alerts: false,
      exclude_labels:,
      exclude_titles:,
      repos:,
    )
  end

  subject(:github_fetcher) do
    described_class.new(team, dependency_prs: false)
  end

  let(:fake_octokit_client) { double(Octokit::Client) }
  let(:whitehall_repo_name) { "#{ENV['SEAL_ORGANISATION']}/whitehall" }
  let(:govuk_docker_repo_name) { "#{ENV['SEAL_ORGANISATION']}/govuk-docker" }
  let(:content_store_repo_name) { "#{ENV['SEAL_ORGANISATION']}/content-store" }
  let(:expected_open_prs) do
    [
      {
        title: "[FOR DISCUSSION ONLY] Remove Whitehall.case_study_preview_host",
        link: "https://github.com/alphagov/whitehall/pull/2266",
        author: "mattbostock",
        repo: "whitehall",
        branch: "sample-branch-1",
        comments_count: 1,
        thumbs_up: 1,
        approved: false,
        created: Date.parse("2015-07-13 ((2457217j,0s,0n),+0s,2299161j)"),
        updated: Date.parse("2015-07-13 ((2457217j,0s,0n),+0s,2299161j)"),
        marked_ready_for_review_at: nil,
        security_label: nil,
        labels: wip_or_not,
      },
      {
        title: "Remove all Import-related code",
        link: "https://github.com/alphagov/govuk-docker/pull/2248",
        author: "tekin",
        repo: "govuk-docker",
        branch: "sample-branch-1",
        comments_count: 5,
        thumbs_up: 0,
        approved: true,
        created: Date.parse("2015-07-17 ((2457221j,0s,0n),+0s,2299161j)"),
        updated: Date.parse("2015-07-17 ((2457221j,0s,0n),+0s,2299161j)"),
        marked_ready_for_review_at: nil,
        security_label: nil,
        labels: [],
      },
      {
        approved: false,
        author: "lauramipsum",
        comments_count: 0,
        labels: [],
        link: "https://github.com/alphagov/content-store/pull/2295",
        repo: "content-store",
        branch: "sample-branch-1",
        thumbs_up: 0,
        title: "Enable ssh key signing",
        created: Date.parse("2015-07-17 ((2457221j,0s,0n),+0s,2299161j)"),
        updated: Date.parse("2015-07-17 ((2457221j,0s,0n),+0s,2299161j)"),
        marked_ready_for_review_at: Date.new(2015, 7, 18),
        security_label: nil,
      },
    ]
  end

  let(:exclude_labels) { nil }
  let(:exclude_titles) { nil }
  let(:repos) { %w[whitehall govuk-docker content-store] }

  let(:pull_2266) do
    double(Sawyer::Resource,
           user: double(Sawyer::Resource, login: "mattbostock"),
           title: "[FOR DISCUSSION ONLY] Remove Whitehall.case_study_preview_host",
           html_url: "https://github.com/alphagov/whitehall/pull/2266",
           number: 2266,
           review_comments: 1,
           comments: 0,
           created_at: "2015-07-13 01:00:44 UTC",
           updated_at: "2015-07-13 01:00:44 UTC",
           draft: false,
           head: double(Sawyer::Resource, ref: "sample-branch-1"),
           base: double(Sawyer::Resource, repo: double(Sawyer::Resource, name: "whitehall")),
           labels: [
             { name: "wip" },
           ])
  end

  let(:pull_2248) do
    double(Sawyer::Resource,
           user: double(Sawyer::Resource, login: "tekin"),
           title: "Remove all Import-related code",
           html_url: "https://github.com/alphagov/govuk-docker/pull/2248",
           number: 2248,
           review_comments: 1,
           comments: 4,
           created_at: "2015-07-17 01:00:44 UTC",
           updated_at: "2015-07-17 01:00:44 UTC",
           draft: false,
           head: double(Sawyer::Resource, ref: "sample-branch-1"),
           base: double(Sawyer::Resource, repo: double(Sawyer::Resource, name: "govuk-docker")),
           labels: [])
  end

  let(:pull_2295) do
    double(Sawyer::Resource,
           user: double(Sawyer::Resource, login: "lauramipsum"),
           title: "Enable ssh key signing",
           html_url: "https://github.com/alphagov/content-store/pull/2295",
           number: 2295,
           review_comments: 0,
           comments: 0,
           created_at: "2015-07-17 01:00:44 UTC",
           updated_at: "2015-07-17 01:00:44 UTC",
           draft: false,
           head: double(Sawyer::Resource, ref: "sample-branch-1"),
           base: double(Sawyer::Resource, repo: double(Sawyer::Resource, name: "content-store")),
           labels: [])
  end

  # GraphQL payloads for each PR, keyed by PR number.
  let(:graphql_prs) do
    {
      2266 => {
        comments: { totalCount: 0,
                    nodes: [
                      { body: "You should add more seal images on the front end" },
                      { body: "Sure! I have done it now" },
                      { body: "LGTM :+1:" },
                    ] },
        reviewThreads: { nodes: [{ comments: { totalCount: 1 } }] },
        approvals: { totalCount: 0 },
        readyForReview: { nodes: [] },
      },
      2248 => {
        comments: { totalCount: 4,
                    nodes: [
                      { body: "Could you embed a seal song?" },
                      { body: "Sure! Please send me the recording" },
                    ] },
        reviewThreads: { nodes: [{ comments: { totalCount: 1 } }] },
        approvals: { totalCount: 1 },
        readyForReview: { nodes: [] },
      },
      2295 => {
        comments: { totalCount: 0, nodes: [] },
        reviewThreads: { nodes: [] },
        approvals: { totalCount: 0 },
        readyForReview: { nodes: [{ createdAt: "2015-07-18T02:00:44Z" }] },
      },
    }
  end

  let(:titles) { github_fetcher.list_pull_requests.map { |pr| pr[:title] } }

  let(:no_prs) { [] }

  before do
    allow(Octokit::Client).to receive(:new).and_return(fake_octokit_client)
    allow(fake_octokit_client).to receive(:auto_paginate=).with(false)

    allow(fake_octokit_client).to receive(:pull_requests).with(
      "alphagov/whitehall", { state: :open, sort: :updated, direction: :desc, per_page: 50 }
    ).and_return([pull_2266])

    allow(fake_octokit_client).to receive(:pull_requests).with(
      "alphagov/govuk-docker", { state: :open, sort: :updated, direction: :desc, per_page: 50 }
    ).and_return([pull_2248])

    allow(fake_octokit_client).to receive(:pull_requests).with(
      "alphagov/content-store", { state: :open, sort: :updated, direction: :desc, per_page: 50 }
    ).and_return([pull_2295])

    allow(fake_octokit_client).to receive(:post).with("/graphql", kind_of(String)) do |_path, body|
      numbers = JSON.parse(body)["query"].scan(/pr_(\d+):/).flatten.map(&:to_i)
      { data: { repository: numbers.to_h { |number| [:"pr_#{number}", graphql_prs.fetch(number)] } } }
    end

    allow(fake_octokit_client).to receive(:get).with(
      "https://api.github.com/repos/alphagov/whitehall/dependabot/alerts",
      accept: "application/vnd.github+json",
      state: "open",
    ).and_return([])

    allow(fake_octokit_client).to receive(:get).with(
      "https://api.github.com/repos/alphagov/govuk-docker/dependabot/alerts",
      accept: "application/vnd.github+json",
      state: "open",
    ).and_return([])

    allow(fake_octokit_client).to receive(:get).with(
      "https://api.github.com/repos/alphagov/content-store/dependabot/alerts",
      accept: "application/vnd.github+json",
      state: "open",
    ).and_return([])
  end

  shared_examples_for "fetching from GitHub" do
    describe "#list_pull_requests" do
      it "displays open pull requests open on the team's repos" do
        expect(github_fetcher.list_pull_requests).to match expected_open_prs.sort_by { |pr| pr[:date] }.reverse
      end
    end
  end

  context "labels turned on" do
    let(:use_labels) { true }

    context 'excluding "designer" label' do
      let(:exclude_labels) { %w[designer] }
      let(:wip_or_not) { %w[wip] }

      it_behaves_like "fetching from GitHub"
    end

    context 'excluding "wip" label' do
      let(:exclude_labels) { %w[wip] }

      it "filters out the wip" do
        expect(titles).to include("Remove all Import-related code")
        expect(titles).not_to include("[FOR DISCUSSION ONLY] Remove Whitehall.case_study_preview_host")
      end
    end
  end

  context "title exclusions" do
    let(:use_labels) { false }

    context "excluding no titles" do
      let(:wip_or_not) { [] }

      it_behaves_like "fetching from GitHub"
    end

    context 'excluding "BLAH BLAH BLAH" title' do
      let(:exclude_titles) { ["BLAH BLAH BLAH"] }
      let(:wip_or_not) { [] }

      it_behaves_like "fetching from GitHub"
    end

    context 'excluding "DISCUSSION" title' do
      let(:exclude_titles) { ["FOR DISCUSSION ONLY"] }

      it "filters out the DISCUSSION" do
        expect(titles).not_to include("[FOR DISCUSSION ONLY] Remove Whitehall.case_study_preview_host")
        expect(titles).to include("Remove all Import-related code")
      end
    end
  end

  describe "Workflow checks" do
    let(:bad_workflow_content) { "rubbish" }
    let(:good_workflow_content) { "dXNlczogYWxwaGFnb3YvZ292dWstaW5mcmFzdHJ1Y3R1cmUvLmdpdGh1Yi93\nb3JrZmxvd3MvZGVwZW5kZW5jeS1yZXZpZXcueW1sQG1haW4KdXNlczogYWxw\naGFnb3YvZ292dWstaW5mcmFzdHJ1Y3R1cmUvLmdpdGh1Yi93b3JrZmxvd3Mv\nY29kZXFsLWFuYWx5c2lzLnltbEBtYWluCnVzZXM6IGFscGhhZ292L2dvdnVr\nLWluZnJhc3R1Y3R1cmUvLmdpdGh1Yi93b3JrZmxvd3MvYnJha2VtYW4ueW1s\nQG1haW4\n".unpack1("m") }
    let(:repos) { %w[repo1] }
    let(:use_labels) { false }

    before do
      allow(github_fetcher).to receive(:ignored_ci_repos).and_return([])
      allow(github_fetcher).to receive(:rails_app?).with("repo1").and_return(false)
    end

    context "when workflow file exists and checks are present" do
      it "returns true" do
        allow(github_fetcher).to receive(:fetch_workflows).with("repo1").and_return({ ci: good_workflow_content, security: nil })

        expect(github_fetcher.check_team_repos_ci).to match({ "repo1" => true })
      end
    end

    context "when workflow file exists and checks are not present" do
      it "returns false" do
        allow(github_fetcher).to receive(:fetch_workflows).with("repo1").and_return({ ci: bad_workflow_content, security: nil })

        expect(github_fetcher.check_team_repos_ci).to match({ "repo1" => false })
      end
    end

    context "when neither ci file nor security file exist" do
      it "returns true" do
        allow(github_fetcher).to receive(:fetch_workflows).with("repo1").and_return(nil)

        expect(github_fetcher.check_team_repos_ci).to match({ "repo1" => true })
      end
    end

    context "when repo in ignore list" do
      it "returns true" do
        allow(github_fetcher).to receive(:ignored_ci_repos).and_return(%w[repo1])

        expect(github_fetcher.check_team_repos_ci).to match({ "repo1" => true })
      end
    end

    context "when ci and security files exist and checks are mixed" do
      it "returns true if any file contains required checks" do
        allow(github_fetcher).to receive(:fetch_workflows).with("repo1").and_return({ ci: bad_workflow_content, security: good_workflow_content })

        expect(github_fetcher.check_team_repos_ci).to match({ "repo1" => true })
      end

      it "returns false if no file contains required checks" do
        allow(github_fetcher).to receive(:fetch_workflows).with("repo1").and_return({ ci: bad_workflow_content, security: bad_workflow_content })

        expect(github_fetcher.check_team_repos_ci).to match({ "repo1" => false })
      end
    end
  end

  describe "#dependency_prs_merged_yesterday" do
    let(:target_date) do
      Date.today.monday? ? Date.today - 3 : Date.today - 1
    end

    let(:use_labels) { false }
    let(:shallow_merged_1) do
      double(Sawyer::Resource,
             user: double(Sawyer::Resource, login: "dependabot[bot]"),
             number: 111,
             base: double(Sawyer::Resource, repo: double(Sawyer::Resource, name: "whitehall")),
             merged_at: target_date.to_time,
             draft: false)
    end

    let(:shallow_merged_2) do
      double(Sawyer::Resource,
             user: double(Sawyer::Resource, login: "dependabot[bot]"),
             number: 222,
             base: double(Sawyer::Resource, repo: double(Sawyer::Resource, name: "govuk-docker")),
             merged_at: target_date.to_time,
             draft: false)
    end

    let(:graphql_prs) do
      {
        111 => { mergedBy: { login: "govuk-ci" } },
        222 => { mergedBy: { login: "alice" } },
      }
    end

    before do
      allow(fake_octokit_client).to receive(:pull_requests).with(
        "alphagov/whitehall",
        { state: :closed, sort: :updated, direction: :desc, per_page: 50 },
      ).and_return([shallow_merged_1])

      allow(fake_octokit_client).to receive(:pull_requests).with(
        "alphagov/govuk-docker",
        { state: :closed, sort: :updated, direction: :desc, per_page: 50 },
      ).and_return([shallow_merged_2])

      allow(fake_octokit_client).to receive(:pull_requests).with(
        "alphagov/content-store",
        { state: :closed, sort: :updated, direction: :desc, per_page: 50 },
      ).and_return([])
    end

    it "returns totals and splits auto vs manual merges for Dependabot PRs merged yesterday" do
      stats = github_fetcher.dependency_prs_merged_yesterday

      expect(stats[:total]).to eq(2)
      expect(stats[:auto]).to eq(1)
      expect(stats[:manual]).to eq(1)
      expect(stats[:auto_percentage]).to eq(50)
      expect(stats[:manual_percentage]).to eq(50)
    end

    it "fetches who merged the PRs with one GraphQL call per repo, not one REST call per PR" do
      expect(fake_octokit_client).not_to receive(:pull_request)

      github_fetcher.dependency_prs_merged_yesterday

      expect(fake_octokit_client).to have_received(:post).with("/graphql", kind_of(String)).twice
    end

    it "leaves out PRs whose details could not be fetched" do
      allow(fake_octokit_client).to receive(:post).with("/graphql", kind_of(String)).and_raise(StandardError, "boom")

      expect(github_fetcher.dependency_prs_merged_yesterday[:total]).to eq(0)
    end
  end

  describe "#list_pull_requests API usage" do
    let(:use_labels) { false }

    it "makes no per-PR REST calls" do
      %i[pull_request issue_comments get].each do |method|
        expect(fake_octokit_client).not_to receive(method)
      end

      expect(github_fetcher.list_pull_requests.size).to eq(3)
    end

    it "makes one GraphQL call per repo that has PRs" do
      github_fetcher.list_pull_requests

      expect(fake_octokit_client).to have_received(:post).with("/graphql", kind_of(String)).exactly(3).times
    end

    it "batches PRs for a repo into groups of #{GithubFetcher::GRAPHQL_BATCH_SIZE}" do
      prs = (1..(GithubFetcher::GRAPHQL_BATCH_SIZE + 1)).map do |number|
        double(Sawyer::Resource, number:, base: double(Sawyer::Resource, repo: double(Sawyer::Resource, name: "whitehall")))
      end
      allow(fake_octokit_client).to receive(:post).and_return({ data: { repository: {} } })

      github_fetcher.send(:fetch_pr_details, prs, "id")

      expect(fake_octokit_client).to have_received(:post).twice
    end

    it "uses defaults for PRs in a batch that fails, rather than dropping them" do
      allow(fake_octokit_client).to receive(:post).with("/graphql", kind_of(String)).and_raise(StandardError, "boom")

      expect(github_fetcher.list_pull_requests).to all(include(comments_count: 0, thumbs_up: 0, approved: false, marked_ready_for_review_at: nil))
    end

    context "when only dependency PRs are wanted" do
      subject(:github_fetcher) { described_class.new(team, dependency_prs: true) }

      let(:dependabot_pr) do
        double(Sawyer::Resource,
               user: double(Sawyer::Resource, login: "dependabot[bot]"),
               title: "Bump rails from 7.0.0 to 7.0.1",
               html_url: "https://github.com/alphagov/whitehall/pull/1",
               number: 1,
               created_at: "2015-07-17 01:00:44 UTC",
               updated_at: "2015-07-17 01:00:44 UTC",
               draft: false,
               head: double(Sawyer::Resource, ref: "dependabot/bundler/rails-7.0.1"),
               base: double(Sawyer::Resource, repo: double(Sawyer::Resource, name: "whitehall")),
               labels: [])
      end
      let(:graphql_prs) do
        { 1 => { comments: { totalCount: 0, nodes: [] }, reviewThreads: { nodes: [] }, approvals: { totalCount: 0 }, readyForReview: { nodes: [] } } }
      end

      before do
        allow(fake_octokit_client).to receive(:pull_requests).with(
          "alphagov/whitehall", { state: :open, sort: :updated, direction: :desc, per_page: 50 }
        ).and_return([pull_2266, dependabot_pr])
      end

      it "only fetches details for the dependency PRs" do
        queries = []
        allow(fake_octokit_client).to receive(:post).with("/graphql", kind_of(String)) do |_path, body|
          queries << JSON.parse(body)["query"]
          { data: { repository: { pr_1: graphql_prs[1] } } }
        end

        titles = github_fetcher.list_pull_requests.map { |pr| pr[:title] }

        expect(titles).to eq(["Bump rails from 7.0.0 to 7.0.1"])
        expect(queries.size).to eq(1)
        expect(queries.first).to include("pr_1:")
        expect(queries.first).not_to include("pr_2266:")
      end
    end
  end

  describe "#fetch_all_prs (private)" do
    let(:use_labels) { false }

    it "fetches PRs for the given state and filters out drafts" do
      draft_pr = double(Sawyer::Resource, draft: true)

      allow(fake_octokit_client).to receive(:pull_requests).with(
        "alphagov/whitehall",
        { state: :open, sort: :updated, direction: :desc, per_page: 50 },
      ).and_return([pull_2266, draft_pr])

      allow(fake_octokit_client).to receive(:pull_requests).with(
        "alphagov/govuk-docker",
        { state: :open, sort: :updated, direction: :desc, per_page: 50 },
      ).and_return([])

      allow(fake_octokit_client).to receive(:pull_requests).with(
        "alphagov/content-store",
        { state: :open, sort: :updated, direction: :desc, per_page: 50 },
      ).and_return([])

      prs = github_fetcher.send(:fetch_all_prs, :open)
      expect(prs).to eq([pull_2266])
    end

    it "returns an empty array when the GitHub call raises" do
      allow(fake_octokit_client).to receive(:pull_requests).and_raise(StandardError.new("boom"))

      expect { github_fetcher.send(:fetch_all_prs, :open) }.not_to raise_error
      expect(github_fetcher.send(:fetch_all_prs, :open)).to eq([])
    end
  end
end
