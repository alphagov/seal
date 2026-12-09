require "octokit"
require "time"
require "yaml"
require_relative "security_alert_handler"

class GithubFetcher
  # GraphQL requests are batched per repo; keep each query comfortably
  # inside GitHub's node limit.
  GRAPHQL_BATCH_SIZE = 25

  OPEN_PR_FIELDS = <<~GRAPHQL.freeze
    comments(first: 100) { totalCount nodes { body } }
    reviewThreads(first: 100) { nodes { comments { totalCount } } }
    approvals: reviews(states: APPROVED, first: 1) { totalCount }
    readyForReview: timelineItems(itemTypes: [READY_FOR_REVIEW_EVENT], last: 1) {
      nodes { ... on ReadyForReviewEvent { createdAt } }
    }
  GRAPHQL

  MERGED_PR_FIELDS = "mergedBy { login }".freeze

  # Used when details can't be fetched, so one bad batch doesn't lose the PR.
  NO_DETAILS = { comments_count: 0, thumbs_up: 0, approved: false, marked_ready_for_review_at: nil }.freeze

  def initialize(team, dependency_prs: false)
    @organisation = ENV["SEAL_ORGANISATION"]
    @github = Octokit::Client.new(access_token: ENV["GITHUB_TOKEN"])
    @github.api_endpoint = ENV["GITHUB_API_ENDPOINT"] if ENV["GITHUB_API_ENDPOINT"]
    @github.auto_paginate = false
    @use_labels = team.use_labels
    @exclude_labels = team.exclude_labels.map(&:downcase).uniq
    @exclude_titles = team.exclude_titles.map(&:downcase).uniq
    @labels = {}
    @repos = team.repos
    @include_security_alerts = team.security_alerts
    @dependency_prs = dependency_prs
    @repo_security_alerts = {}
    @security_alert_handler = dependency_prs && @include_security_alerts ? SecurityAlertHandler.new(github, organisation, repos) : nil
  end

  def list_pull_requests
    prs = fetch_all_prs(:open)
      .reject { |pr| hidden?(pr) }
      .select { |pr| dependency_pr?(pr) == @dependency_prs }
    details = fetch_open_pr_details(prs)

    prs
      .map { |pr| present_pull_request(pr, details[pr_key(pr)] || NO_DETAILS) }
      .sort_by { |pr| pr[:date] }.reverse
  rescue StandardError => e
    puts "Error listing pull requests: #{e.message}"
    []
  end

  def dependency_prs_merged_yesterday
    target_date = if Date.today.monday?
                    Date.today - 3
                  else
                    Date.today - 1
                  end

    merged_prs = fetch_all_prs(:closed).select do |pr|
      pr.merged_at &&
        pr.merged_at.to_date == target_date &&
        pr.user.login.include?("dependabot")
    end

    merged_by = fetch_pr_details(merged_prs, MERGED_PR_FIELDS)
    merged_prs_full = merged_prs.filter_map { |pr| merged_by[pr_key(pr)] }

    total  = merged_prs_full.size
    auto   = merged_prs_full.count { |pr| pr.dig(:mergedBy, :login) == "govuk-ci" }
    manual = total - auto

    {
      total: total,
      auto: auto,
      manual: manual,
      auto_percentage: total.positive? ? ((auto.to_f / total) * 100).round : 0,
      manual_percentage: total.positive? ? ((manual.to_f / total) * 100).round : 0,
    }
  end

  def check_team_repos_ci
    repos.each_with_object({}) { |repo, scans_enabled| scans_enabled[repo] = has_required_scans?(repo) }
  end

  def security_alerts_count
    @security_alert_handler&.security_alerts_count
  end

  def github_api_errors
    @security_alert_handler&.github_api_errors || 0
  end

  def code_scanning_alerts_count
    @security_alert_handler&.code_scanning_alerts_count
  end

private

  attr_reader :use_labels,
              :security_alerts,
              :exclude_labels,
              :exclude_titles,
              :repos,
              :organisation,
              :github

  def fetch_all_prs(state)
    repos.flat_map do |repo|
      @repo_security_alerts[repo] = @security_alert_handler.filter_security_alerts(repo) if @security_alert_handler

      prs = github.pull_requests(
        "#{organisation}/#{repo}",
        state: state,
        sort: :updated,
        direction: :desc,
        per_page: 50,
      )

      prs.reject(&:draft)
    rescue StandardError => e
      puts "Error fetching #{state} pull requests from GitHub for repo #{repo}: #{e.message}"
      []
    end
  end

  def present_pull_request(pull_request, details)
    repo = pull_request.base.repo.name
    security_label = @dependency_prs && @include_security_alerts ? @security_alert_handler.label_for_branch(pull_request.head.ref, pull_request.title, @repo_security_alerts[repo]) : nil

    {
      title: pull_request.title,
      link: pull_request.html_url,
      author: pull_request.user.login,
      repo:,
      branch: pull_request.head.ref,
      updated: Date.parse(pull_request.updated_at.to_s),
      created: Date.parse(pull_request.created_at.to_s),
      labels: labels(pull_request),
      security_label:,
      **details,
    }
  rescue StandardError => e
    puts "Error presenting pull request #{pull_request.html_url}: #{e.message}"
    {}
  end

  def dependency_pr?(pull_request)
    pull_request.user.login.include?("dependabot") || pull_request.head.ref.start_with?("renovate")
  end

  def pr_key(pull_request)
    [pull_request.base.repo.name, pull_request.number]
  end

  # Comments, thumbs up, approval and ready-for-review time for every PR, via
  # GraphQL rather than four REST calls per PR.
  def fetch_open_pr_details(prs)
    fetch_pr_details(prs, OPEN_PR_FIELDS).transform_values do |data|
      {
        comments_count: data.dig(:comments, :totalCount).to_i + data[:reviewThreads][:nodes].sum { |t| t.dig(:comments, :totalCount).to_i },
        thumbs_up: data[:comments][:nodes].sum { |c| c[:body].to_s.scan(/:\+1:/).count },
        approved: data.dig(:approvals, :totalCount).to_i.positive?,
        marked_ready_for_review_at: ready_for_review_date(data),
      }
    end
  end

  def ready_for_review_date(data)
    created_at = data.dig(:readyForReview, :nodes)&.filter_map { |event| event[:createdAt] }&.max
    created_at && Time.iso8601(created_at).to_date
  end

  # Returns { [repo, number] => pull request fields hash }. PRs in a batch that
  # fails are left out, so callers fall back to defaults for them.
  def fetch_pr_details(prs, fields)
    prs.group_by { |pr| pr.base.repo.name }.each_with_object({}) do |(repo, repo_prs), details|
      repo_prs.each_slice(GRAPHQL_BATCH_SIZE) do |batch|
        repository = graphql_repository(repo, batch, fields)
        batch.each do |pr|
          data = repository && repository[:"pr_#{pr.number}"]
          details[[repo, pr.number]] = data if data
        end
      rescue StandardError => e
        puts "Error fetching details for #{repo} PRs #{batch.map(&:number).join(', ')}: #{e.message}"
      end
    end
  end

  def graphql_repository(repo, prs, fields)
    selections = prs.map { |pr| "pr_#{pr.number}: pullRequest(number: #{pr.number.to_i}) { #{fields} }" }
    query = "query($owner: String!, $name: String!) { repository(owner: $owner, name: $name) { #{selections.join(' ')} } }"
    response = github.post("/graphql", { query:, variables: { owner: organisation, name: repo } }.to_json).to_h
    raise response[:errors].map { |e| e[:message] }.join("; ") if response[:errors]&.any? && response.dig(:data, :repository).nil?

    response.dig(:data, :repository)
  end

  def labels(pull_request)
    return [] unless use_labels

    pull_request.labels.map { |label| label[:name].downcase }
  rescue StandardError => e
    puts "Error fetching labels for PR #{pull_request.html_url}: #{e.message}"
    []
  end

  def hidden?(pull_request)
    excluded_label?(pull_request) || excluded_title?(pull_request.title)
  rescue StandardError => e
    puts "Error checking hidden status for PR #{pull_request.html_url}: #{e.message}"
    false
  end

  def excluded_label?(pull_request)
    exclude_labels.any? { |e| labels(pull_request).include?(e) }
  end

  def excluded_title?(title)
    exclude_titles.any? { |t| title.downcase.include?(t) }
  end

  def marked_ready_for_review_at(pull_request, repo)
    events = github.get("repos/#{organisation}/#{repo}/issues/#{pull_request.number}/timeline")
    events.filter { |e| e.event == "ready_for_review" }.map(&:created_at).max
  rescue StandardError => e
    puts "Error fetching marked ready for review time for PR #{pull_request.html_url}: #{e.message}"
    nil
  end

  def ignored_ci_repos
    YAML.load_file(File.join(File.dirname(__FILE__), "../ignored_ci_repos.yml"))
  end

  def rails_app?(repo)
    gemfile = github.contents("#{organisation}/#{repo}", path: "Gemfile")
    gemfile.content.unpack1("m").include?("\ngem \"rails\"")
  rescue Octokit::NotFound
    false
  end

  def fetch_workflows(repo)
    ci_yml = fetch_file_content(repo, ".github/workflows/ci.yml")
    security_yml = fetch_file_content(repo, ".github/workflows/security.yml")

    return nil if ci_yml.nil? && security_yml.nil?

    { ci: ci_yml, security: security_yml }
  end

  def fetch_file_content(repo, path)
    github.contents("#{organisation}/#{repo}", path:).content.unpack1("m")
  rescue Octokit::NotFound
    nil
  end

  def has_required_scans?(repo)
    return true if ignored_ci_repos.include?(repo)

    workflows = fetch_workflows(repo)
    return true if workflows.nil? # if workflows are not present assume no scans are needed

    scans_needed = rails_app?(repo) ? %i[sca sast brakeman] : %i[sca sast]
    scans_needed.all? do |scan_type|
      workflows.values.any? { |workflow| has_scan?(workflow, scan_type) }
    end
  end

  def has_scan?(workflow, scan_type)
    return false if workflow.nil?

    case scan_type
    when :sca
      workflow.include?("uses: alphagov/govuk-infrastructure/.github/workflows/dependency-review.yml@main")
    when :sast
      workflow.include?("uses: alphagov/govuk-infrastructure/.github/workflows/codeql-analysis.yml@main")
    when :brakeman
      workflow.include?("uses: alphagov/govuk-infrastructure/.github/workflows/brakeman.yml@main") ||
        workflow.include?("bundle exec brakeman")
    end
  end
end
