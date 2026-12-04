require 'health'

config = Rails.configuration
config.health_checks = Health.new(timeout_in_seconds_per_check: 2, num_retries_per_check: 2)
  .add_check(
    name: 'db',
    get_response: -> { ActiveRecord::Base.connection.execute('SELECT 1').present? },
    check_response: ->(response) { response == true })
  .add_check(
    name: 'prisonApi',
    get_response: -> { Health.ping("#{config.prison_api_host}/health/ping") })
  .add_check(
    name: 'prisonerSearchApi',
    get_response: -> { Health.ping("#{config.prisoner_search_host}/health/ping") })
  .add_check(
    name: 'complexityOfNeedApi',
    get_response: -> { Health.ping("#{config.complexity_api_host}/health/ping") },
    check_response: ->(response) { response == 'pong' })
  .add_check(
    name: 'dpsFrontendComponentsApi',
    get_response: -> { Health.ping("#{config.dps_frontend_components_api_host}/ping") })
  .add_check(
    name: 'keyworkerApi',
    get_response: -> { Health.ping("#{config.keyworker_api_host}/health/ping") })
  .add_check(
    name: 'managePomCasesAndDeliusApi',
    get_response: -> { Health.ping("#{config.manage_pom_cases_and_delius_host}/health/ping") })
  .add_check(
    name: 'hmppsAuth',
    get_response: -> { Health.ping("#{config.nomis_oauth_host}/auth/ping") },
    check_response: ->(response) { response == 'pong' })
  .add_check(
    name: 'tieringApi',
    get_response: -> { Health.ping("#{config.tiering_api_host}/health/ping") })
  .add_check(
    name: 'assessRisksAndNeedsApi',
    get_response: -> { Health.ping("#{config.assess_risks_and_needs_api_host}/health/ping") })
  .add_check(
    name: 'prisonAlertsApi',
    get_response: -> { Health.ping("#{config.prison_alerts_api_host}/health/ping") })
  .add_check(
    name: 'mailboxRegisterApi',
    get_response: -> { Health.ping("#{config.mailbox_register_api_host}/health/ping") })
  .add_check(
    name: 'nomisUserRolesApi',
    get_response: -> { Health.ping("#{config.nomis_user_roles_api_host}/health/ping") })
