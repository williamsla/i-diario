# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ExamPostingPendingReportsController, type: :controller do
  render_views

  let(:entity) { Entity.find_by(domain: 'test.host') }
  let(:user) { create(:user, :with_user_role_administrator) }

  around(:each) do |example|
    entity.using_connection { example.run }
  end

  before do
    sign_in(user)
    request.env['REQUEST_PATH'] = ''
  end

  def grant_report(target_user, permission = Permissions::READ)
    role = target_user.current_user_role.role
    role.permissions.find_or_initialize_by(feature: 'exam_posting_pending_reports').tap do |role_permission|
      role_permission.permission = permission
      role_permission.save_without_auditing
    end
    target_user.reload
  end

  describe 'GET #index' do
    it 'shows the report for an administrator with permission' do
      grant_report(user)

      get :index, params: { locale: 'pt-BR' }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('Pendências de envio ao i-Educar')
      expect(response.body).to include('Todas as escolas')
    end

    it 'redirects an administrator without the permission' do
      get :index, params: { locale: 'pt-BR' }

      expect(response).to redirect_to(root_path)
    end

    it 'redirects an employee even with the permission' do
      employee = create(:user, :with_user_role_employee)
      grant_report(employee)
      sign_in(employee)

      get :index, params: { locale: 'pt-BR' }

      expect(response).to redirect_to(root_path)
    end

    it 'redirects a teacher even with the permission' do
      teacher = create(:user, :with_user_role_teacher)
      grant_report(teacher)
      sign_in(teacher)

      get :index, params: { locale: 'pt-BR' }

      expect(response).to redirect_to(root_path)
    end
  end
end
