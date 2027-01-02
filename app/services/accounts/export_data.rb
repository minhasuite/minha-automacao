module Accounts
  # Os dados da empresa num Hash legível (LGPD): conta, empresa, membros e
  # notificações. Cada tabela do domínio que chegar entra aqui.
  class ExportData
    def self.call(tenant, user) = new(tenant, user).call

    def initialize(tenant, user)
      @tenant = tenant
      @user = user
    end

    def call
      ActsAsTenant.with_tenant(@tenant) do
        {
          exported_at: Time.current.iso8601,
          user: { name: @user.name, email: @user.email, role: @user.role, created_at: @user.created_at.iso8601,
                  news_seen_on: @user.news_seen_on&.iso8601, news_seen_ids: Array(@user.news_seen_ids) },
          company: CompanySerializer.new(@tenant).to_h,
          members: @tenant.users.order(:name).map { |u| { name: u.name, email: u.email, role: u.role, joined_at: u.created_at.iso8601 } },
          notifications: Notification.order(:created_at).map { |n| n.slice(:kind, :title, :body, :read_at, :created_at) },
          sites: SiteSerializer.new(Site.order(:name)).to_h,
          # Papel por local e os painéis permitidos (mobile-ajustes: `dashboard_ids`, nil = todos).
          site_memberships: SiteMembership.order(:created_at).map { |r| r.as_json(only: %w[site_id user_id role area_ids dashboard_ids expires_at]) },
          # Acesso técnico temporário (issues#133): quem, onde, até quando e quem liberou/encerrou.
          support_accesses: SupportAccess.order(:created_at).map { |r| r.as_json(except: "tenant_id") },
          areas: AreaSerializer.new(Area.order(:name)).to_h,
          devices: DeviceSerializer.new(Device.order(:name), params: { reveal: @user.admin? }).to_h,
          points: PointSerializer.new(Point.order(:key), params: { reveal: @user.admin? }).to_h,
          # Leituras ficam de fora (volume); o histórico de comandos e eventos vai.
          commands: CommandSerializer.new(Command.includes(:point).order(:created_at)).to_h,
          events: Event.order(:at).map { |e| e.slice(:point_id, :kind, :payload, :source, :at) },
          # Automação (F4): as regras como estão no banco.
          **[ PointLink, Scene, Schedule, NotifyRule, AlertRule, Alert, Dashboard, DashboardDraftStep, Blueprint, CustomHealthCheck, AssistCustomIntent, AssistCustomResponse, CardTemplate, PairingBridge, PairingJoin ].to_h do |m|
            [ m.table_name.to_sym, m.order(:created_at).map { |r| r.as_json(except: "tenant_id") } ]
          end,
          # Automações (F6): a definição publicada e o rascunho (sem o token do webhook).
          automations: Automation.order(:created_at).map { |r| r.as_json(except: %w[tenant_id webhook_token]) },
          # Dados (Lote 2): conjuntos e registros; IA: contas sem a chave e o uso.
          datasets: Dataset.order(:created_at).map { |r| r.as_json(except: "tenant_id") },
          packages: Package.order(:created_at).map { |r| r.as_json(except: "tenant_id") },
          dataset_records: DatasetRecord.order(:created_at).limit(100_000).map { |r| r.as_json(except: "tenant_id") },
          ai_accounts: AiAccount.order(:provider).map { |r| r.as_json(except: %w[tenant_id api_key]) },
          ai_calls: AiCall.order(:created_at).map { |r| r.as_json(except: "tenant_id") },
          # Diagnóstico com IA do resumo diário (issues#137): as leituras guardadas (30 dias).
          digest_diagnoses: DigestDiagnosis.order(:date, :created_at).map { |r| r.as_json(except: "tenant_id") },
          # Ideias 10 e 11: aparelhos com painel e links de convidado (sem o digest do token).
          panel_devices: PanelDevice.order(:created_at).map { |r| r.as_json(except: "tenant_id") },
          guest_links: GuestLink.order(:created_at).map { |r| r.as_json(except: %w[tenant_id token_digest]) },
          # Instalações da central: sem o digest do token nem o token do túnel (issues#143), que só sai no resumo.
          installations: Installation.order(:created_at).map { |r| r.as_json(except: %w[tenant_id token_digest tunnel_token]) },
          external_refs: ExternalRef.order(:created_at).map { |r| r.as_json(except: "tenant_id") },
          shadow_reports: ShadowReport.order(:created_at).map { |r| r.as_json(except: "tenant_id") },
          # Rotina diária de aparelhos sem sinal (SignalReport): o que tentou, por aparelho e dia (30 dias).
          device_repairs: DeviceRepair.order(:day, :created_at).map { |r| r.as_json(except: "tenant_id") },
          # Sessões web (WebSession), sem o digest do token.
          web_sessions: WebSession.order(:created_at).map { |r| r.as_json(only: %w[id user_id created_at last_seen_at revoked_at]) },
          # Entradas por hora da loja (issues#325): só o número, por integração e hora.
          foot_traffic_hours: FootTrafficHour.order(:starts_at).map { |r| r.as_json(except: "tenant_id") },
          # Cartões de comando da Minha Eva (minhasuite/issues#330): ids, comando, estado e o cartão mostrado.
          eva_items: EvaItem.order(:created_at).map { |r| r.as_json(except: "tenant_id") },
          # Integrações (F8): sem as credenciais.
          integrations: Integration.order(:created_at).map { |r| r.as_json(except: %w[tenant_id credentials inventory]) }
        }
      end
    end
  end
end
