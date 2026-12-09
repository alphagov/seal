require "spec_helper"
require_relative "../lib/security_alert_handler"

RSpec.describe SecurityAlertHandler do
  let(:github) { double("Github") }
  let(:organisation) { "test-org" }
  let(:repos) { %w[repo1 repo2] }

  subject(:handler) do
    described_class.new(github, organisation, repos)
  end

  let(:sample_alerts) do
    [
      {
        repo: "repo1",
        package_manager: "npm",
        dependency_name: "lodash",
        vulnerable_version_ranges: [">=4.0.0", "<4.17.13"],
        url: "https://github.com/test-org/repo1/security/dependabot/package-lock.json/npm/lodash/open",
        severity: "high",
      },
      {
        repo: "repo2",
        package_manager: "npm",
        dependency_name: "lodash",
        vulnerable_version_ranges: [">=4.0.0", "<4.17.12"],
        url: "https://github.com/test-org/repo2/security/dependabot/package-lock.json/npm/lodash/open",
        severity: "high",
      },
    ]
  end

  let(:api_response) do
    [
      {
        dependency: {
          package: {
            ecosystem: "npm",
            name: "lodash",
          },
        },
        security_vulnerability: {
          vulnerable_version_range: ">=4.0.0, <4.17.13",
          severity: "high",
        },
        html_url: "https://github.com/test-org/repo1/security/dependabot/package-lock.json/npm/lodash/open",
      },
    ]
  end

  let(:org_alerts) { [] }
  let(:org_alerts_error) { nil }

  before do
    repos.each do |repo|
      allow(github).to receive(:get).with(
        "https://api.github.com/repos/test-org/#{repo}/dependabot/alerts",
        accept: "application/vnd.github+json",
        state: "open",
      ).and_return(api_response)

      allow(github).to receive(:get).with(
        "https://api.github.com/repos/test-org/#{repo}/code-scanning/alerts",
        accept: "application/vnd.github+json",
      ).and_return([
        { state: "open" },
        { state: "closed" },
      ])
    end

    allow(github).to receive(:paginate) do
      raise org_alerts_error if org_alerts_error

      org_alerts
    end
    allow(handler).to receive(:fetch_security_alerts).and_return(sample_alerts)
  end

  describe "#security_alerts_count" do
    context "when GitHub API errors occur" do
      let(:org_alerts_error) { StandardError.new("API error") }

      before do
        allow(github).to receive(:get).and_raise(StandardError.new("API error"))
      end

      it "returns 0 for security_alerts_count" do
        handler = SecurityAlertHandler.new(github, organisation, repos)
        expect(handler.security_alerts_count).to eq(0)
      end

      it "returns 4 for github_api_errors" do
        handler = SecurityAlertHandler.new(github, organisation, repos)
        expect(handler.github_api_errors).to eq(4)
      end
    end

    context "when there are no security alerts" do
      before do
        allow(github).to receive(:get).and_return([])
      end

      it "returns 0 for security_alerts_count" do
        handler = SecurityAlertHandler.new(github, organisation, repos)
        expect(handler.security_alerts_count).to eq(0)
      end
    end

    context "when one of the repositories does not have Dependabot enabled and the rest do" do
      before do
        allow(github).to receive(:get).with(
          "https://api.github.com/repos/test-org/#{repos[0]}/dependabot/alerts",
          accept: "application/vnd.github+json",
          state: "open",
        ).and_raise(Octokit::NotFound)

        allow(github).to receive(:get).with(
          "https://api.github.com/repos/test-org/#{repos[1]}/dependabot/alerts",
          accept: "application/vnd.github+json",
          state: "open",
        ).and_return(api_response)
      end

      it "does not count dependabot being enabled as an error" do
        handler = SecurityAlertHandler.new(github, organisation, repos)
        expect(handler.security_alerts_count).to eq(1)
        expect(handler.github_api_errors).to eq(0)
      end
    end

    context "when the API errors for one repo, one does not have dependabot configured, and a third repo does" do
      let(:repos) { %w[repo1 repo2 repo3] }

      before do
        allow(github).to receive(:get).with(
          "https://api.github.com/repos/test-org/#{repos[0]}/dependabot/alerts",
          accept: "application/vnd.github+json",
          state: "open",
        ).and_raise(Octokit::NotFound)

        allow(github).to receive(:get).with(
          "https://api.github.com/repos/test-org/#{repos[1]}/dependabot/alerts",
          accept: "application/vnd.github+json",
          state: "open",
        ).and_return(api_response)

        allow(github).to receive(:get).with(
          "https://api.github.com/repos/test-org/#{repos[2]}/dependabot/alerts",
          accept: "application/vnd.github+json",
          state: "open",
        ).and_raise(StandardError.new("API error"))
      end

      it "has one security alert" do
        handler = SecurityAlertHandler.new(github, organisation, repos)
        expect(handler.security_alerts_count).to eq(1)
      end

      it "has one api error" do
        handler = SecurityAlertHandler.new(github, organisation, repos)
        expect(handler.github_api_errors).to eq(1)
      end
    end

    it "returns the total number of security alerts" do
      expect(handler.security_alerts_count).to eq(2)
    end
  end

  describe "#filter_security_alerts" do
    it "filters security alerts by repo" do
      filtered_alerts = handler.filter_security_alerts("repo1")
      expect(filtered_alerts.length).to eq(1)
      expect(filtered_alerts.first[:repo]).to eq("repo1")
    end
  end

  describe "#label_for_branch" do
    let(:branch) { "dependabot/npm/lodash-4.17.13" }
    let(:title) { "Bump lodash from 4.16.12 to 4.17.13" }
    let(:alerts_for_repo) { handler.filter_security_alerts("repo1") }

    context "when the branch solves a security alert" do
      it "returns a hash with the security label information" do
        label = handler.label_for_branch(branch, title, alerts_for_repo)
        expect(label).to be_a(Hash)
        expect(label[:url]).to eq("https://github.com/test-org/repo1/security/dependabot?q=package:lodash+is:open")
        expect(label[:severity]).to eq("high")
        expect(label[:count]).to eq(1)
      end
    end

    context "when the branch doesn't solve any security alert" do
      let(:branch) { "dependabot/npm/lodash-4.16.12" }
      let(:title) { "Bump lodash from 4.16.11 to 4.16.12" }

      it "returns nil" do
        label = handler.label_for_branch(branch, title, alerts_for_repo)
        expect(label).to be_nil
      end
    end
  end

  describe "#code_scanning_alerts_count" do
    context "when the org-wide endpoint is readable" do
      let(:org_alerts) do
        [
          { repository: { name: "repo1" } },
          { repository: { name: "repo1" } },
          { repository: { name: "repo2" } },
          { repository: { name: "not-in-this-team" } },
        ]
      end

      it "counts open alerts for this team's repos only" do
        expect(handler.code_scanning_alerts_count).to eq(3)
      end

      it "asks only for open alerts, from the org endpoint, once" do
        handler

        expect(github).to have_received(:paginate).with(
          "https://api.github.com/orgs/test-org/code-scanning/alerts",
          hash_including(state: "open"),
        ).once
      end

      it "makes no per-repo code scanning calls" do
        handler

        expect(github).not_to have_received(:get).with(%r{/code-scanning/alerts}, anything)
      end

      it "doesn't count repos without code scanning as errors" do
        expect(handler.github_api_errors).to eq(0)
      end
    end

    context "when the token can't read org-wide alerts" do
      let(:org_alerts_error) { Octokit::Forbidden.new }

      it "falls back to counting open alerts repo by repo" do
        expect(handler.code_scanning_alerts_count).to eq(2)
      end

      it "doesn't count the failed org-wide call as an API error" do
        expect(handler.github_api_errors).to eq(0)
      end

      it "counts failing per-repo calls as API errors" do
        allow(github).to receive(:get).with(%r{repo1/code-scanning/alerts}, anything).and_raise(Octokit::NotFound)

        handler = described_class.new(github, organisation, repos)

        expect(handler.code_scanning_alerts_count).to eq(1)
        expect(handler.github_api_errors).to eq(1)
      end
    end
  end
end
