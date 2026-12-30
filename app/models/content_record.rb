class ContentRecord < ApplicationRecord
  include Audit
  include ColumnsLockable
  include TeacherRelationable
  include Translatable

  not_updatable only: :classroom_id
  teacher_relation_columns only: :classroom

  audited
  has_associated_audits

  acts_as_copy_target

  belongs_to :classroom
  belongs_to :teacher
  belongs_to :student, optional: true

  has_enumeration_for :entry_type, with: ContentRecordEntryTypes, skip_validation: true

  attr_writer :unity_id
  attr_writer :contents_tags
  attr_writer :objectives_tags
  attr_accessor :creator_type

  has_one :discipline_content_record, dependent: :delete
  has_one :knowledge_area_content_record, dependent: :delete

  has_many :content_records_contents, dependent: :destroy
  deferred_has_many :contents, through: :content_records_contents
  has_many :objectives_content_records, dependent: :destroy
  deferred_has_many :objectives, through: :objectives_content_records
  has_many :content_record_attachments, dependent: :destroy

  accepts_nested_attributes_for :contents
  accepts_nested_attributes_for :objectives, allow_destroy: true
  accepts_nested_attributes_for :content_record_attachments,
                                allow_destroy: true,
                                reject_if: :blank_content_record_attachment?

  # validates_date :record_date, on_or_before: -> { Date.current }
  validates :unity_id, presence: true
  validates :classroom, presence: true
  validates :record_date, presence: true, school_calendar_day: true, posting_date: true
  validates :daily_activities_record, presence: true, if: :require_daily_activities_record?
  validates :teacher, presence: true
  validate :at_least_one_content
  validate :attachments_total_size

  delegate :grades, :grade_ids, :first_grade, to: :classroom

  scope :by_unity_id, lambda { |unity_id| joins(:classroom).merge(Classroom.by_unity(unity_id)) }
  scope :by_teacher_id, lambda { |teacher_id| where(teacher_id: teacher_id) }

  attr_accessor :objectives_created_at_position

  def to_s
    return discipline_content_record.discipline.to_s if discipline_content_record
    return knowledge_area_content_record.knowledge_areas.first.to_s if knowledge_area_content_record
  end

  def self.fromLastDays days
    start_date = (Date.current - days.days).to_date
    where('record_date >= ? ', start_date)
  end

  def school_calendar
    return if classroom.blank?

    CurrentSchoolCalendarFetcher.new(unity, classroom, classroom.year).fetch
  end

  def unity
    return classroom.unity if classroom

    Unity.find(unity_id) if unity_id
  end

  def unity_id
    classroom.try(:unity_id) || @unity_id
  end

  def contents_tags
    if @contents_tags.present?
      ContentTagConverter::tags_to_json(@contents_tags)
    end
  end

  def contents_ordered
    if content_records_contents.loaded?
      content_records_contents.sort_by { |item| item.id.to_i }.map(&:content).compact
    else
      contents.order(' "content_records_contents"."id" ')
    end
  end

  def objectives_ordered
    if objectives_content_records.loaded?
      objectives_content_records.sort_by { |item| item.position.to_i }.map(&:objective).compact
    else
      objectives.order('objectives_content_records.position')
    end
  end

  def origin=(value)
    return origin if persisted?

    super(value)
  end

  private

  def at_least_one_content
    if content_ids.blank?
      errors.add(:contents, :at_least_one_content)
    end
  end

  def blank_content_record_attachment?(attrs)
    values = attrs.to_h.with_indifferent_access

    values[:id].blank? &&
      values[:attachment].blank? &&
      values[:attachment_cache].blank? &&
      values[:description].blank?
  end

  def attachments_total_size
    total = content_record_attachments.reject(&:marked_for_destruction?).sum do |item|
      item.attachment&.file&.size.to_i
    end
    return if total <= 30_000_000

    errors.add(:base, :attachments_total_size)
  end

  def require_daily_activities_record?
    return false if general_configuration.require_daily_activities_record_does_not_require?
    return true if general_configuration.require_daily_activities_record_always?

    require_discipline_content_records? || require_knowledge_area_content_records?
  end

  def require_discipline_content_records?
    has_discipline_content_record = discipline_content_record.present? || creator_type.eql?('discipline_content_record')
    has_discipline_content_record && general_configuration.require_daily_activities_record_on_discipline_content_records?
  end

  def require_knowledge_area_content_records?
    has_knowledge_area_content_record = knowledge_area_content_record.present? || creator_type.eql?('knowledge_area_content_record')
    has_knowledge_area_content_record && general_configuration.require_daily_activities_record_on_knowledge_area_content_records?
  end

  def general_configuration
    @general_configuration ||= GeneralConfiguration.current
  end

  public

  # Há aula de reposição nesta data para o professor e a turma.
  # discipline_id, quando informado, limita à disciplina do registro.
  def make_up_on_date?(discipline_id: nil)
    return false if teacher_id.blank? || classroom.blank? || record_date.blank?

    absences = TeacherAbsence.by_teacher(teacher_id)
                             .with_make_up
                             .where(make_up_date: record_date.to_date)
                             .for_classroom_or_unity(classroom.id, classroom.unity_id)
    absences = TeacherAbsence.scope_by_discipline(absences, discipline_id) if discipline_id.present?

    absences.exists? || OptionalHoliday.make_up_on_date?(
      classroom: classroom,
      date: record_date,
      unity_id: classroom.unity_id
    )
  end

  def additional_entry?(type = entry_type)
    [ContentRecordEntryTypes::MAKEUP, ContentRecordEntryTypes::EXTRA_ACTIVITY].include?(type.to_s)
  end

  # O rótulo (reposição) identifica o lançamento da reposição.
  # No dia que também tem aula normal, o registro dessa aula fica só com a data.
  def show_optional_holiday_makeup_label?(discipline_ids: nil)
    return false if classroom.blank? || record_date.blank?
    return false if additional_entry?
    return false unless OptionalHoliday.make_up_on_date?(
      classroom: classroom,
      date: record_date,
      unity_id: classroom.unity_id
    )

    ids = Array(discipline_ids).flatten.compact
    ids = [discipline_content_record.discipline_id] if ids.blank? && discipline_content_record&.discipline_id.present?
    if ids.blank? && knowledge_area_content_record.present?
      ids = knowledge_area_content_record.knowledge_areas.flat_map(&:discipline_ids).uniq
    end
    return true if ids.blank? || LessonsBoard.effective_for_classroom(classroom.id).blank?

    weekday = SchoolSaturdaysMapping.weekday_name_for(record_date, school_calendar: school_calendar)
    ids.none? do |discipline_id|
      LessonsBoard.allocations_on_date(
        classroom_id: classroom.id,
        date: record_date,
        weekday: weekday,
        discipline_id: discipline_id
      ).present?
    end
  end

  def entry_type_label
    return unless has_attribute?(:entry_type)

    type = entry_type.to_s
    return if type.blank? || type == ContentRecordEntryTypes::REGULAR

    ContentRecordEntryTypes.t(type)
  end

  # existing_records são os outros lançamentos da mesma turma, data e disciplina/área.
  # O segundo só entra como reposição (se houver reposição no dia) ou atividade extra.
  # O primeiro, sem tipo, continua válido enquanto o outro já for o lançamento adicional.
  def additional_entry_denial(existing_records, discipline_id: nil)
    records = Array(existing_records)
    return nil if records.empty?
    return :limit_reached if records.size >= 2

    case entry_type.to_s
    when ContentRecordEntryTypes::EXTRA_ACTIVITY
      return nil if persisted? && !entry_type_changed?
      return :extra_activity_not_allowed unless extra_activity_allowed?

      nil
    when ContentRecordEntryTypes::MAKEUP
      makeup_choice_denial(discipline_id)
    else
      other_type = records.first.content_record&.entry_type
      return nil if additional_entry?(other_type)
      return :limit_reached unless extra_activity_allowed? || make_up_on_date?(discipline_id: discipline_id)

      :choice_required
    end
  end

  def apply_additional_entry_error!(owner, denial)
    case denial
    when :makeup_not_scheduled
      owner.errors.add(:base, :makeup_not_scheduled)
      errors.add(:entry_type, :makeup_not_scheduled)
    when :extra_activity_not_allowed
      owner.errors.add(:base, :extra_activity_not_allowed)
      errors.add(:entry_type, :extra_activity_not_allowed)
    when :choice_required
      owner.errors.add(:base, :entry_type_required)
      errors.add(:entry_type, :choice_required)
    end
  end

  def extra_activity_allowed?
    GeneralConfiguration.allow_extra_activity_on_content_records?
  end

  def makeup_choice_denial(discipline_id)
    return nil unless entry_type.to_s == ContentRecordEntryTypes::MAKEUP
    return nil if persisted? && !entry_type_changed?
    return nil if make_up_on_date?(discipline_id: discipline_id)

    :makeup_not_scheduled
  end
end
