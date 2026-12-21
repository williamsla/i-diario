# frozen_string_literal: true

class AddExamPostingPendingReportsPermissionToAdministrators < ActiveRecord::Migration[5.0]
  def up
    Role.where(access_level: AccessLevel::ADMINISTRATOR).find_each do |role|
      permission = role.permissions.find_or_initialize_by(feature: 'exam_posting_pending_reports')
      permission.permission = Permissions::CHANGE
      permission.save_without_auditing
    end
  end

  def down
    RolePermission.where(feature: 'exam_posting_pending_reports').delete_all
  end
end
