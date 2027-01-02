module Accounts
  # "Zerar dados": apaga o CONTEÚDO da empresa e deixa em pé a empresa, os
  # membros e o login.
  # Cada tabela do domínio que chegar entra em MODELS (filhos antes dos pais).
  # As sessões web (WebSession) também saem: os outros navegadores pedem login de novo; quem zerou segue
  # logado (Web::SettingsController#wipe refaz a sessão dele).
  class WipeData
    MODELS = [ EvaItem, Installation, CustomHealthCheck, AssistCustomResponse, AssistCustomIntent, Package, CardTemplate, ShadowAction, ShadowReport, ExternalRef, AutomationRun, AutomationVersion, Automation, Blueprint, GuestLink, PanelDevice, DashboardDraftStep, DashboardVersion, Dashboard, Alert, AlertRule, NotifyRule, Schedule, Scene, PointLink, Command, DatasetRecord, Dataset, Event, Tagging, Tag, SupportAccess, DigestDiagnosis, SiteMembership, PairingJoin, PairingBridge, DeviceRepair, Point, Device, FootTrafficHour, Integration, Area, Site, Notification, WebSession ].freeze

    def self.call(tenant) = new(tenant).call

    def initialize(tenant)
      @tenant = tenant
    end

    def call
      ActsAsTenant.with_tenant(@tenant) do
        ActiveRecord::Base.transaction do
          counts = MODELS.to_h { |m| [ m.table_name, m.count ] }
          MODELS.each(&:delete_all)
          counts
        end
      end
    end
  end
end
