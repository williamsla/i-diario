$(function () {
  'use strict';
  const flashMessages = new FlashMessages();
  let errors = {};

  let periodCheckToken = 0;

  $('#lessons_board_period').on('change', function () {
    checkPeriodAvailable();
  });

  $('input.table_lessons_td_select').on('change', function () {
    let teacher_discipline_classroom_id = $(this).val();
    let lesson_number = $(this).closest('tr').find('[data-id="lesson_number"]').val();
    let weekday = $(this).closest('td').find('[data-id="weekday"]').val();
    let classroom_id = $('#lessons_board_classroom_id').select2('val');

    checkExistsTeacherOnLessonNumberAndWeekday(teacher_discipline_classroom_id, lesson_number, weekday, classroom_id);
  })

  $('#btn-submit').on('click', function (e) {
    e.preventDefault();
    clearEmptyTeachers();
    for (let prop in errors) {
      if (errors[prop]) {
        flashMessages.error(errors[prop]);
        return
      }
    }
    $('#form-submit').submit();
  })

  function checkPeriodAvailable() {
    errors['period'] = null;

    let period = $('#lessons_board_period').select2('val');
    let classroomsGradeId = $('#lessons_board_classrooms_grade_id').val();
    let lessonsBoardId = $('#form-submit').data('lessons-board-id');

    if (!period || !classroomsGradeId) {
      return;
    }

    let token = ++periodCheckToken;

    $.ajax({
      url: Routes.not_exists_by_classroom_and_period_lessons_boards_pt_br_path({
        classrooms_grade_id: classroomsGradeId,
        period: period,
        except_id: lessonsBoardId,
        format: 'json'
      }),
      success: function (data) {
        if (token !== periodCheckToken) {
          return;
        }

        if (data && data.id) {
          errors['period'] = 'Já existe um quadro de aulas ativo para esta turma, série e período.';
          flashMessages.error(errors['period']);
        } else {
          errors['period'] = null;
          flashMessages.pop('');
        }
      },
      error: function () {
        if (token !== periodCheckToken) {
          return;
        }

        flashMessages.error('Ocorreu um erro ao validar o período do quadro de aulas.');
      }
    });
  }

  function checkExistsTeacherOnLessonNumberAndWeekday(teacher_discipline_classroom_id, lesson_number, weekday, classroom_id) {
    if (_.isEmpty(teacher_discipline_classroom_id) || teacher_discipline_classroom_id === 'empty' || _.isEmpty(lesson_number) || _.isEmpty(weekday) || _.isEmpty(classroom_id)) {
      return;
    }
    $.ajax({
      url: Routes.teacher_in_other_classroom_lessons_boards_pt_br_path({
        teacher_discipline_classroom_id: teacher_discipline_classroom_id,
        lesson_number: lesson_number,
        weekday: weekday,
        classroom_id: classroom_id,
        format: 'json'
      }),
      success: function(data) {
        if (data != false) {
          errors[weekday + '-' + lesson_number] = data.table.message
          flashMessages.error(data.table.message);
        } else {
          errors[weekday + '-' + lesson_number] = null
          flashMessages.pop('');
        }
      },
      error: function() {
        flashMessages.error('Ocorreu um erro ao buscar os vínculos do professor.');
      }
    });
  }

  function clearEmptyTeachers() {
    $("input[id*='_teacher_discipline_classroom_id']").each(function (index, teacher_discipline_classroom_id) {
      if ($(teacher_discipline_classroom_id).val() == 'empty') {
        $(teacher_discipline_classroom_id).val('')
      }
    })
  }
});
