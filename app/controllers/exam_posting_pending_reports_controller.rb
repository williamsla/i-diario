# frozen_string_literal: true

class ExamPostingPendingReportsController < ApplicationController
  def index
    authorize ExamPostingPendingReport

    @unities = Unity.ordered
    @year = current_school_year.presence || Date.current.year
    @unity_id = params[:unity_id]
    @only_errors = params[:only_errors]
    @report = ExamPostingPendingReport.new(
      year: @year,
      unity_id: @unity_id,
      only_errors: @only_errors
    )
  end
end
