module ContentRecordHelper
  def content_record_destroy?(content_record)
    content_record.teacher.id == current_teacher.try(:id) || current_user.current_role_is_admin_or_employee?
  end

  def content_record_entry_type_badge(content_record)
    return if content_record.blank?
    return unless content_record.has_attribute?(:entry_type)

    type = content_record.entry_type.to_s
    return if type.blank? || type == ContentRecordEntryTypes::REGULAR

    content_tag(:span, ContentRecordEntryTypes.t(type), class: 'label label-info', style: 'margin-left: 6px;')
  end
end
