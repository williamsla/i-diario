# frozen_string_literal: true

class OptionalHolidaysController < ApplicationController
  has_scope :page, default: 1
  has_scope :per, default: 10
  has_scope :by_description, in: :filter

  before_action :require_current_unity, only: [:edit, :update]
  before_action :set_optional_holiday, only: [:show, :edit, :update, :destroy, :history]
  before_action :require_allow_to_modify_prev_years, only: [:create, :update, :destroy]

  def index
    @optional_holidays = fetch_optional_holidays
    authorize @optional_holidays
  end

  def show
    authorize @optional_holiday
  end

  def new
    @optional_holiday = OptionalHoliday.new(
      year: current_school_year,
      holiday_date: Date.current,
      periods: %w[1 2 3],
      makeup_scope: OptionalHolidayMakeupScope::MUNICIPAL
    )
    authorize @optional_holiday
    load_course_makeup_fields
  end

  def create
    @optional_holiday = OptionalHoliday.new(resource_params)
    @optional_holiday.user = current_user
    @optional_holiday.year = current_school_year if @optional_holiday.year.blank?

    authorize @optional_holiday

    if save_administrator_holiday
      @optional_holiday.reload
      OptionalHolidayCalendarSynchronizer.new(@optional_holiday).sync
      flash[:notice] = I18n.t('flash.optional_holidays.create.notice')
      respond_with @optional_holiday, location: optional_holidays_path
    else
      load_course_makeup_fields
      render :new
    end
  end

  def edit
    authorize @optional_holiday
    load_unity_makeup
    load_course_makeup_fields
  end

  def update
    authorize @optional_holiday

    saved = if administrator?
              save_administrator_holiday
            else
              save_unity_makeup
            end

    if saved
      @optional_holiday.reload
      OptionalHolidayCalendarSynchronizer.new(@optional_holiday).sync
      flash[:notice] = update_notice
      respond_with @optional_holiday, location: optional_holidays_path
    else
      load_unity_makeup
      load_course_makeup_fields
      render :edit
    end
  end

  def destroy
    authorize @optional_holiday
    OptionalHolidayCalendarSynchronizer.new(@optional_holiday).destroy_events
    @optional_holiday.destroy
    flash[:notice] = I18n.t('flash.optional_holidays.destroy.notice')
    respond_with @optional_holiday, location: optional_holidays_path
  end

  def history
    authorize @optional_holiday
    respond_with @optional_holiday
  end

  helper_method :administrator?

  private

  def resource_params
    permitted = params.require(:optional_holiday).permit(
      :holiday_date,
      :description,
      :makeup_scope,
      :make_up_date,
      :periods,
      make_up_dates: [],
      periods: [],
      optional_holiday_attachments_attributes: [
        :id,
        :attachment,
        :_destroy
      ]
    )
    permitted.delete(:make_up_dates)
    permitted[:year] = current_school_year
    permitted[:periods] = Array(permitted[:periods]).join(',').split(',').map(&:strip).reject(&:blank?)
    permitted
  end

  def set_optional_holiday
    @optional_holiday = OptionalHoliday.includes(
      :optional_holiday_attachments,
      :optional_holiday_general_makeups,
      optional_holiday_course_makeups: :course,
      optional_holiday_unity_makeups: [:unity, :course]
    ).find(params[:id])
  end

  def fetch_optional_holidays
    apply_scopes(
      OptionalHoliday
        .includes(
          :optional_holiday_unity_makeups,
          :optional_holiday_course_makeups,
          :optional_holiday_general_makeups,
          :optional_holiday_attachments
        )
        .by_year(current_school_year)
        .ordered
    )
  end

  def load_unity_makeup
    return unless current_unity
    return if administrator? || @optional_holiday.makeup_scope_municipal?

    @updating_existing_makeup = @optional_holiday.optional_holiday_unity_makeups.any? { |makeup|
      makeup.persisted? && makeup.unity_id == current_unity.id
    }
  end

  def save_administrator_holiday
    prepare_course_makeup_fields
    was_new = @optional_holiday.new_record?
    saved = false

    OptionalHoliday.transaction do
      updated = was_new ? @optional_holiday.save : @optional_holiday.update(resource_params)
      raise ActiveRecord::Rollback unless updated
      raise ActiveRecord::Rollback unless persist_general_makeups!
      raise ActiveRecord::Rollback unless persist_prepared_course_makeups!

      saved = true
    end

    restore_unsaved_holiday if was_new && !saved
    saved
  end

  def restore_unsaved_holiday
    @optional_holiday.instance_variable_set(:@new_record, true)
    @optional_holiday.id = nil
  end

  def save_unity_makeup
    unless @optional_holiday.makeup_scope_by_school?
      @optional_holiday.errors.add(:makeup_scope, :school_cannot_inform)
      return false
    end

    @updating_existing_makeup = @optional_holiday.optional_holiday_unity_makeups.any? { |makeup|
      makeup.persisted? && makeup.unity_id == current_unity.id
    }
    prepare_course_makeup_fields

    saved = false
    OptionalHoliday.transaction do
      raise ActiveRecord::Rollback unless persist_school_general_makeups!
      raise ActiveRecord::Rollback unless persist_prepared_course_makeups!

      saved = true
    end

    saved
  end

  def load_course_makeup_fields
    return if @course_makeup_fields
    return if administrator? && @optional_holiday.makeup_scope_by_school?

    prepare_course_makeup_fields
  end

  def prepare_course_makeup_fields
    return if @course_makeup_fields

    capture_submitted_general_dates
    unity_id = administrator? ? nil : current_unity&.id
    submitted = course_makeup_params
    courses = OptionalHoliday.courses_for_year(
      @optional_holiday.year.presence || current_school_year,
      unity_id: unity_id
    )

    @course_makeup_fields = courses.map do |course|
      dates = if course_makeups_submitted?
                date_strings_from(submitted[course.id.to_s] || {})
              else
                existing_course_dates(unity_id, course)
              end
      { course: course, dates: dates.presence || [''] }
    end
  end

  def existing_course_dates(unity_id, course)
    records = if unity_id
                @optional_holiday.optional_holiday_unity_makeups.select { |makeup|
                  makeup.unity_id == unity_id.to_i && makeup.course_id == course.id && makeup.make_up_date.present?
                }
              else
                @optional_holiday.optional_holiday_course_makeups.select { |makeup|
                  makeup.course_id == course.id && makeup.make_up_date.present?
                }
              end
    records.map { |makeup| l(makeup.make_up_date) }
  end

  def persist_general_makeups!
    if @optional_holiday.makeup_scope_by_school?
      @optional_holiday.optional_holiday_general_makeups.destroy_all
      return true
    end
    return true unless general_dates_submitted?

    makeup_writer.replace_municipal_general!(submitted_general_dates)
  end

  def persist_school_general_makeups!
    makeup_writer.replace_school_general!(current_unity, submitted_general_dates)
  end

  def persist_prepared_course_makeups!
    if administrator? && @optional_holiday.makeup_scope_by_school?
      @optional_holiday.optional_holiday_course_makeups.destroy_all
      return true
    end

    return true unless course_makeups_submitted?

    unity = administrator? ? nil : current_unity
    @course_makeup_fields.to_a.all? do |field|
      makeup_writer.replace_course!(field[:course], field[:dates], unity: unity)
    end
  end

  def makeup_writer
    @makeup_writer ||= OptionalHolidayMakeupWriter.new(@optional_holiday, user: current_user)
  end

  def course_makeups_submitted?
    params[:optional_holiday].present? && params[:optional_holiday].key?(:course_makeups)
  end

  def course_makeup_params
    permitted = params.fetch(:optional_holiday, ActionController::Parameters.new)
                      .permit(course_makeups: [:id, :course_id, :make_up_date, { make_up_dates: [] }])
    raw = permitted[:course_makeups]
    return {} if raw.blank?

    raw.to_h.each_with_object({}) do |(course_id, attrs), result|
      result[course_id.to_s] = attrs.symbolize_keys
    end
  end

  def capture_submitted_general_dates
    return unless general_dates_submitted?

    values = submitted_general_dates.map { |value| value.to_s.strip }.reject(&:blank?)
    @general_make_up_date_values = values.presence || ['']
  end

  def general_dates_submitted?
    holiday_params = params[:optional_holiday]
    holiday_params.present? && (holiday_params.key?(:make_up_date) || holiday_params.key?(:make_up_dates))
  end

  def submitted_general_dates
    holiday_params = params[:optional_holiday] || {}
    values = []
    values.concat(Array(holiday_params[:make_up_dates])) if holiday_params.key?(:make_up_dates)
    values << holiday_params[:make_up_date] if holiday_params[:make_up_date].present?
    values
  end

  def date_strings_from(attrs)
    attrs = attrs.to_h.symbolize_keys
    values = []
    values.concat(Array(attrs[:make_up_dates])) if attrs.key?(:make_up_dates)
    values << attrs[:make_up_date] if attrs.key?(:make_up_date)
    values.map { |value| value.to_s.strip }.reject(&:blank?).uniq
  end

  def update_notice
    if administrator?
      I18n.t('flash.optional_holidays.update.notice')
    elsif @updating_existing_makeup
      I18n.t('flash.optional_holidays.update.school_makeup_update_notice')
    else
      I18n.t('flash.optional_holidays.update.school_makeup_notice')
    end
  end

  def administrator?
    current_user.current_user_role&.role&.access_level == AccessLevel::ADMINISTRATOR
  end
end
