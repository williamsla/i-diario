# frozen_string_literal: true

class ExamPostingPendingReportPolicy < ApplicationPolicy
  def index?
    user.administrator? && user.can_show?(:exam_posting_pending_reports)
  end

  protected

  def feature_name
    :exam_posting_pending_reports
  end
end
